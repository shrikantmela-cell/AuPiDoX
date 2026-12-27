"""AuPiDoX opaque-box E2E validation modules."""

from .spec_schema import validate_all_specs, load_tier_specs
from .static_compliance_probes import (
    STATIC_PROBE_IDS,
    UI_CONTRACT_PROBE_IDS,
    run_static_or_ui_probe,
)
from .sqlite_crypto_probes import (
    SQLITE_CRYPTO_PROBE_IDS,
    run_sqlite_crypto_probe,
)
from .swift_bridge import (
    SWIFT_PROBE_IDS,
    run_swift_behavioral_probe,
)

ALL_KNOWN_PROBE_IDS = (
    set(STATIC_PROBE_IDS)
    | set(UI_CONTRACT_PROBE_IDS)
    | set(SQLITE_CRYPTO_PROBE_IDS)
    | set(SWIFT_PROBE_IDS)
)

__all__ = [
    "ALL_KNOWN_PROBE_IDS",
    "STATIC_PROBE_IDS",
    "UI_CONTRACT_PROBE_IDS",
    "SQLITE_CRYPTO_PROBE_IDS",
    "SWIFT_PROBE_IDS",
    "validate_all_specs",
    "load_tier_specs",
    "run_static_or_ui_probe",
    "run_sqlite_crypto_probe",
    "run_swift_behavioral_probe",
]
