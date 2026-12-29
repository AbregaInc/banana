from pathlib import Path
import argparse
import json
import sqlite3

root = Path(__file__).resolve().parents[2]
target = Path(__file__).resolve().parent / "runtime" / "food-names.json"
query = "SELECT name FROM foods"


def food_names():
    resources = root / "Banana" / "Resources"
    url = (resources / "Foods.sqlite").as_uri() + "?mode=ro&immutable=1"
    with sqlite3.connect(url, uri=True) as database:
        terms = {name.partition(",")[0] for name, in database.execute(query)}
    for row in json.loads((resources / "GenericFoods.json").read_text())["foods"]:
        terms.update(row["names"])
    excluded = set()
    for row in json.loads((root / "tools" / "food-nutrients.json").read_text())["nutrients"]:
        excluded.update([row["key"], row["name"], *row["aliases"]])
    names = {" ".join(name.lower().split()) for name in terms}
    names.difference_update(name.lower() for name in excluded)
    return sorted(name for name in names if name and all(part.isalpha() for part in name.split()))


if __name__ == "__main__":
    options = argparse.ArgumentParser()
    options.add_argument("--write", action="store_true")
    values = food_names()
    if options.parse_args().write:
        target.write_text(json.dumps(values, ensure_ascii=False, indent=2) + "\n")
    elif json.loads(target.read_text()) != values:
        raise SystemExit("Regenerate the food search terms from the bundled catalog.")
    print(len(values), "distinct public food terms")
