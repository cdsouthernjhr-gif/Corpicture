"""Downloads the undamaged photos for train.py: Open Images V7 validation photos that are CC BY 2.0, half with a face.

  python photos.py FOLDER

The choice is always the same. attribution.csv names the author and the page of every photo.
"""
import csv
import io
import random
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from PIL import Image

TABLES = "https://storage.googleapis.com/openimages/"
PHOTO = "https://open-images-dataset.s3.amazonaws.com/validation/{}.jpg"
FACE = "/m/0dzct"


def table(path):
    with urllib.request.urlopen(TABLES + path, timeout=120) as r:
        return csv.DictReader(io.StringIO(r.read().decode("utf-8")))


def main():
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    photos = {r["ImageID"]: r for r in table("2018_04/validation/validation-images-with-rotation.csv")
              if "by/2.0" in r["License"] and r["Rotation"] in ("", "0.0")}
    faces = {r["ImageID"] for r in table("v5/validation-annotations-bbox.csv")
             if r["LabelName"] == FACE and float(r["XMax"]) - float(r["XMin"]) > 0.08}
    random.seed(1)
    with_face, without = sorted(faces & set(photos)), sorted(set(photos) - faces)
    random.shuffle(with_face)
    random.shuffle(without)
    chosen = with_face[:1000] + without[:800]

    def get(name):
        with urllib.request.urlopen(PHOTO.format(name), timeout=60) as r:
            photo = Image.open(io.BytesIO(r.read())).convert("RGB")
        photo.thumbnail((900, 900), Image.LANCZOS)
        photo.save(out / f"{name}.jpg", quality=95)

    with ThreadPoolExecutor(16) as pool:
        list(pool.map(get, chosen))
    with open(out / "attribution.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["id", "author", "title", "page", "license"])
        w.writerows([n, photos[n]["Author"], photos[n]["Title"], photos[n]["OriginalLandingURL"], photos[n]["License"]] for n in chosen)


if __name__ == "__main__":
    main()
