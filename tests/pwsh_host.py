"""Finding a PowerShell host, and knowing which hosts a check may accept.

Every pytest bridge needs a PowerShell host, and 89 of them carried their own
copy of the same resolver. The copies were not all the same resolver: they
encoded four different *policies* about which hosts are acceptable, and the
difference is load-bearing.

- A bridge that runs the product needs PowerShell **7.4 or later** — Preflight
  exits on an older host, WPF is not available on Windows PowerShell 5.1, and
  the suites are written for Pester 5.
- A bridge that only reads `Sapwood.ps1` as text, or checks a parse tree, does
  not care which PowerShell answers, so it also accepts Windows PowerShell 5.1.

Getting that distinction wrong does not fail loudly. `_resolve_powershell()`
returning `None` makes the bridge **skip**, and a skip reports success — so a
consolidation that narrowed a policy would silently cost coverage on every
machine that has only the other shell (AUDIT.md finding F19). Each policy below
names the files that used it before consolidation, and
`tests/test_pwsh_host.py` pins the candidate order and the probe behaviour.

`tools/check_repo.py` and the CI workflow publish the pytest pass/skip split so
a change here can be checked against the previous run's numbers.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

#: PowerShell 7.4+ only, verified by asking the candidate its own version. For
#: bridges that run the product or a Pester suite. 70 files used this policy.
POLICY_PRODUCT = "product"

#: As :data:`POLICY_PRODUCT`, but also tries a side-by-side 7-preview install.
#: 3 files used this policy (preflight, enumeration, traversal).
POLICY_PRODUCT_ALLOW_PREVIEW = "product-allow-preview"

#: Any PowerShell that exists, including Windows PowerShell 5.1, and including
#: the absolute System32 path when nothing is on PATH. No version probe: these
#: bridges read the script as text. 14 files used this policy.
POLICY_ANY_SHELL = "any-shell"

#: As :data:`POLICY_ANY_SHELL` without the absolute System32 fallback. 2 files
#: used this policy (the large-tree guard and the golden CSV encoding checks).
POLICY_ANY_SHELL_NO_SYSTEM32 = "any-shell-no-system32"

POLICIES = (
    POLICY_PRODUCT,
    POLICY_PRODUCT_ALLOW_PREVIEW,
    POLICY_ANY_SHELL,
    POLICY_ANY_SHELL_NO_SYSTEM32,
)

#: Policies that must verify the host can actually run the product.
PROBED_POLICIES = (POLICY_PRODUCT, POLICY_PRODUCT_ALLOW_PREVIEW)

MIN_MAJOR_DEFAULT = 7
MIN_MINOR_DEFAULT = 4
PROBE_TIMEOUT_DEFAULT = 30

_ANSI = re.compile(r"\x1b\[[0-9;]*m")


def _program_files() -> str:
    return os.environ.get("ProgramFiles", r"C:\Program Files")


def host_candidates(policy: str = POLICY_PRODUCT) -> tuple[str, ...]:
    """The candidate host paths a policy tries, in order.

    Kept separate from :func:`resolve_powershell` so the order — which decides
    what a machine with several shells actually runs — can be asserted without
    spawning a process.
    """
    if policy not in POLICIES:
        raise ValueError(f"unknown PowerShell host policy: {policy!r}")

    candidates = [
        shutil.which("pwsh"),
        os.path.join(_program_files(), "PowerShell", "7", "pwsh.exe"),
    ]
    if policy == POLICY_PRODUCT_ALLOW_PREVIEW:
        candidates.append(os.path.join(_program_files(), "PowerShell", "7-preview", "pwsh.exe"))
    if policy == POLICY_ANY_SHELL or policy == POLICY_ANY_SHELL_NO_SYSTEM32:
        candidates.extend((shutil.which("powershell"), shutil.which("powershell.exe")))
    if policy == POLICY_ANY_SHELL:
        candidates.append(r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe")
    return tuple(candidate for candidate in candidates if candidate)


def _meets_minimum_version(path: Path, min_major: int, min_minor: int, timeout: int) -> bool:
    """Asks the candidate its own version, because the path does not say.

    `pwsh` on PATH can be a 7.3 preview, and `%ProgramFiles%\\PowerShell\\7` can
    hold any 7.x. A bridge that runs the product must not accept a host the
    product refuses to start on.
    """
    version_cmd = (
        "$v = $PSVersionTable.PSVersion; "
        f"if ($v.Major -gt {min_major} -or "
        f"($v.Major -eq {min_major} -and $v.Minor -ge {min_minor})) {{ exit 0 }} "
        "else { exit 1 }"
    )
    try:
        probe = subprocess.run(
            [str(path), "-NoProfile", "-Command", version_cmd],
            cwd=ROOT,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        # A candidate that cannot be executed is not a host; try the next one.
        return False
    return probe.returncode == 0


def resolve_powershell(
    policy: str = POLICY_PRODUCT,
    min_major: int = MIN_MAJOR_DEFAULT,
    min_minor: int = MIN_MINOR_DEFAULT,
    probe_timeout: int = PROBE_TIMEOUT_DEFAULT,
) -> Path | None:
    """The first candidate host a policy accepts, or `None`.

    `None` means "skip", so the policy argument is the whole decision: narrowing
    it turns an execution into a silent skip.
    """
    for candidate in host_candidates(policy):
        path = Path(candidate)
        if not path.is_file():
            continue
        if policy in PROBED_POLICIES and not _meets_minimum_version(
            path, min_major, min_minor, probe_timeout
        ):
            continue
        return path
    return None


def readable(output: str) -> str:
    """Strips the ANSI colour Pester writes, which otherwise buries the reason.

    A failure message that starts with two escape sequences and reaches the
    assertion after the discovery banner is technically complete and practically
    unreadable (AUDIT.md section 20).
    """
    return _ANSI.sub("", output or "")
