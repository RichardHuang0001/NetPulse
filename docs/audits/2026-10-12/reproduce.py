"""Run audit characterization tests in an isolated copy, leaving application code/data untouched."""
from pathlib import Path
import io
import tarfile
import shutil
import subprocess
import tempfile

support = Path(__file__).resolve().parent
root = support.parents[2]
temporary = tempfile.TemporaryDirectory(prefix="netpulse-audit-")
workspace = Path(temporary.name)
# Reproduce the audited version even after the application has been fixed.
baseline = "6df27843215dea34994decc909f21efaf852cff0"
archive = subprocess.check_output(["git", "-C", str(root), "archive", baseline, "Sources", "Tests", "Package.swift"])
with tarfile.open(fileobj=io.BytesIO(archive)) as source:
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
