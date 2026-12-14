#!/usr/bin/env python3
import argparse
import re
import subprocess
import sys
import tempfile
from pathlib import Path

DEFAULT_ROOT = Path(__file__).resolve().parent.parent
COMMENTED_DECL = re.compile(
    r"^\s*//\s*(?:(?:public|internal|fileprivate|private|open)\s+)*(?:static\s+)?"
    r"(?:(?:var|let)\s+[A-Za-z_]\w*\s*[:=]"
    r"|func\s+[A-Za-z_]\w*\s*[<(]"
    r"|(?:struct|enum|class|extension)\s+[A-Za-z_][\w.]*\s*[:{]"
    r"|typealias\s+[A-Za-z_]\w*\s*="
    r"|case\s+\.?[A-Za-z_]\w*\s*(?:[:(,]|$))"
)
STRING_OR_COMMENT = re.compile(r'"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|//[^\n]*|/\*[\s\S]*?\*/')
RUNTIME_TRAP = re.compile(r"(?<!\.)\b(?:fatalError|preconditionFailure)\s*\(")
TEST_SPAM = re.compile(r"(?<!\.)\b(?:usleep\s*\(|fflush\s*\(\s*stdout\s*\)|print\s*\()")
README_SWIFT_BLOCK = re.compile(r"```swift[ \t]*\r?\n([\s\S]*?)\r?\n```")


def strip_strings_and_comments(source: str) -> str:
    return STRING_OR_COMMENT.sub(lambda m: "\n" * m.group(0).count("\n"), source)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=DEFAULT_ROOT)
    parser.add_argument("--bin-path", default="")
    args = parser.parse_args()
    root = args.root.resolve()
    errors: list[str] = []

    sources_dir, tests_dir = root / "Sources", root / "Tests"
    if not sources_dir.is_dir() or not tests_dir.is_dir():
        errors.append("Missing Sources/ or Tests/ directory")
        swift_files: list[Path] = []
    else:
        swift_files = sorted(sources_dir.rglob("*.swift")) + sorted(tests_dir.rglob("*.swift"))

    for path in swift_files:
        text = path.read_text(encoding="utf-8")
        rel = path.relative_to(root)
        code_only = strip_strings_and_comments(text)
        for m in STRING_OR_COMMENT.finditer(text):
            if m.group(0).startswith("/*"):
                errors.append(f"{rel}: contains /* ... */ comment block")
                break
        for lineno, line in enumerate(text.splitlines(), 1):
            if COMMENTED_DECL.match(line):
                errors.append(f"{rel}:{lineno}: contains commented-out Swift declaration")
        for lineno, line in enumerate(code_only.splitlines(), 1):
            if rel.parts[0] == "Sources" and RUNTIME_TRAP.search(line):
                errors.append(f"{rel}:{lineno}: contains fatalError/preconditionFailure trap in Sources")
            if rel.parts[0] == "Tests" and TEST_SPAM.search(line):
                errors.append(f"{rel}:{lineno}: contains debug print/usleep/fflush in Tests")

    readme_path, pkg_path, license_path = root / "README.md", root / "Package.swift", root / "LICENSE"
    if not readme_path.is_file():
        errors.append("Missing README.md")
    if not pkg_path.is_file():
        errors.append("Missing Package.swift")

    if readme_path.is_file() and pkg_path.is_file():
        readme = readme_path.read_text(encoding="utf-8")
        license_text = license_path.read_text(encoding="utf-8") if license_path.is_file() else ""
        if "MIT License" in license_text and "all rights reserved" in readme.lower():
            errors.append("README.md: 'All Rights Reserved' contradicts MIT LICENSE")

        pkg = pkg_path.read_text(encoding="utf-8")
        pkg_swift = re.search(r"swift-tools-version:\s*(\d+\.\d+)", pkg)
        if pkg_swift:
            for m in re.finditer(r"Swift\s+(\d+\.\d+)", readme):
                if m.group(1) != pkg_swift.group(1):
                    errors.append(f"README.md mentions Swift {m.group(1)}, Package.swift requires {pkg_swift.group(1)}")

        if args.bin_path:
            bin_path = Path(args.bin_path)
            if not bin_path.is_dir():
                errors.append(f"--bin-path does not exist: {bin_path}")
            else:
                swiftc = ["xcrun", "--sdk", "macosx", "swiftc"] if sys.platform == "darwin" else ["swiftc"]
                with tempfile.TemporaryDirectory() as tmpdir:
                    for idx, match in enumerate(README_SWIFT_BLOCK.finditer(readme), 1):
                        snippet = match.group(1)
                        if "import ColorVector" not in snippet:
                            continue
                        tmp_path = Path(tmpdir) / f"snippet_{idx}.swift"
                        tmp_path.write_text(snippet + "\n", encoding="utf-8")
                        cmd = [*swiftc, "-typecheck", "-swift-version", "6", "-I", str(bin_path), "-I", str(bin_path / "Modules"), str(tmp_path)]
                        try:
                            res = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=60)
                            if res.returncode != 0:
                                errors.append(f"README.md swift snippet #{idx} failed typecheck:\n{res.stderr.strip()}")
                        except (OSError, subprocess.TimeoutExpired) as exc:
                            errors.append(f"README.md swift snippet #{idx} check error: {exc}")

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1
    print("Lint OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
