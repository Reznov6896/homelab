"""Every folder with a write-up is linked from the main README, local links exist, SVG files parse."""
import re
import sys
import xml.dom.minidom
from pathlib import Path
from xml.parsers.expat import ExpatError

ROOT = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).parent.parent).resolve()
errors = []

# UPSTREAM.md and DECISIONS.md are read too.
main = (ROOT / "README.md").read_text(encoding="utf-8")
pages = sorted(ROOT.glob("*/README.md"))
for page in pages:
    if f"]({page.parent.name}/)" not in main:
        errors.append(f"{page.parent.name}/ is not linked from README.md")

links = 0
for page in sorted([*ROOT.glob("*.md"), *ROOT.glob("*/*.md")]):
    for target in re.findall(r"\]\(([^)#\s]+)", page.read_text(encoding="utf-8")):
        if not re.match(r"[a-z]+:", target):
            links += 1
            if not (page.parent / target).exists():
                errors.append(f"{page.relative_to(ROOT)}: {target} does not exist")

images = sorted(ROOT.glob("*/*.svg"))
for image in images:
    try:
        xml.dom.minidom.parse(str(image))
    except (ExpatError, OSError) as e:
        errors.append(f"{image.relative_to(ROOT)}: {e}")

print("\n".join(errors) or "no problem")
print(f"{len(pages)} write-ups, {links} local links, {len(images)} images read")
sys.exit(1 if errors or not pages or not links or not images else 0)
