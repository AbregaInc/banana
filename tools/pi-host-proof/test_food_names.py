from pathlib import Path
import importlib.util
import json
import sqlite3
import unittest

spec = importlib.util.spec_from_file_location("food_names", Path(__file__).with_name("food_names.py"))
catalog = importlib.util.module_from_spec(spec)
spec.loader.exec_module(catalog)


class FoodNamesTests(unittest.TestCase):
    def test_terms_are_reproducible_from_the_public_bundle(self):
        names = catalog.food_names()
        self.assertEqual(json.loads(catalog.target.read_text()), names)
        self.assertTrue({"basil", "green beans", "rice", "oats"}.issubset(names))
        self.assertTrue({"coline", "choline", "friends", "guests", "family"}.isdisjoint(names))

    def test_catalog_build_reads_only_the_public_food_names(self):
        file = catalog.root / "Banana" / "Resources" / "Foods.sqlite"
        with sqlite3.connect(file.as_uri() + "?mode=ro&immutable=1", uri=True) as db:
            plan = list(db.execute("EXPLAIN QUERY PLAN " + catalog.query))
            self.assertEqual(len(plan), 1)
            self.assertIn("SCAN foods", plan[0][-1])


if __name__ == "__main__":
    unittest.main()
