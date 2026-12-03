"""Run audit characterization tests in an isolated copy, leaving application code/data untouched."""
from pathlib import Path
import tarfile
import shutil
import subprocess
import tempfile

support = Path(__file__).resolve().parent
temporary = tempfile.TemporaryDirectory(prefix="netpulse-audit-")
workspace = Path(temporary.name)
# Use the bundled source snapshot, independent of the repository's Git history.
with tarfile.open(support / "audit-baseline.tar.gz", "r:gz") as source:
    source.extractall(workspace, filter="data")
shutil.copy2(support / "BoundaryAuditTests.swift", workspace / "Tests/NetPulseTests/BoundaryAuditTests.swift")
# Keep the store and aggregator on the same date for the existing historical fixtures.
fixture = workspace / "Tests/NetPulseTests/TrafficAggregatorTests.swift"
source = fixture.read_text()
source = source.replace("let now = Date()", "let now = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 12))!")
source = source.replace("try body(TrafficStore(fileURL: url), url)", "let auditDate = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 12))!\n        try body(TrafficStore(fileURL: url, now: { auditDate }), url)")
fixture.write_text(source)
print(f"Isolated workspace: {workspace}", flush=True)
print("Tests assert current behavior, including reproduced defects.", flush=True)
try:
    result = subprocess.call(["swift", "test", "--package-path", str(workspace)])
finally:
    temporary.cleanup()
raise SystemExit(result)
