import importlib.util
from pathlib import Path
import sqlite3
import unittest


service = Path(__file__).resolve().parents[2] / 'Service'
spec = importlib.util.spec_from_file_location('feature_access', service / 'tools/feature-access.py')
access = importlib.util.module_from_spec(spec)
spec.loader.exec_module(access)


class FitnessAccessTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.db.executescript("""
            CREATE TABLE accounts(id TEXT PRIMARY KEY);
            CREATE TABLE devices(account_id TEXT, provider_protocol INTEGER);
            CREATE INDEX by_account ON devices(account_id);
            INSERT INTO accounts VALUES ('eligible'), ('legacy'), ('other');
            INSERT INTO devices VALUES ('eligible',1), ('legacy',0);
        """)
        self.db.executescript((service / 'migrations/0049_fitness_access.sql').read_text())

    def change(self, account, enabled, expiry=None):
        sql = access.statement(account, 'fitness', enabled, expiry, 1000)
        write, receipt, _ = sql.split(';')
        for statement in (write, receipt):
            plan = [r[3] for r in self.db.execute('EXPLAIN QUERY PLAN ' + statement)]
            self.assertTrue(any('SEARCH accounts' in step for step in plan), plan)
            self.assertFalse(any('SCAN accounts' in step or 'SCAN devices' in step for step in plan), plan)
        self.db.execute(write)
        return self.db.execute(receipt).fetchone()

    def test_expiring_grant_and_revocation_are_account_scoped(self):
        self.assertEqual(self.change('eligible', True, 2000), (1, 1, 0))
        self.assertEqual(self.change('legacy', True), (0, 1, 1))
        self.assertEqual(self.change('missing', True), (0, 0, 0))
        rows = 'SELECT account_id, enabled, expires_at FROM fitness_access'
        self.assertEqual(self.db.execute(rows).fetchall(), [('eligible', 1, 2000)])
        self.assertEqual(self.change('eligible', False), (1, 1, 0))
        self.assertEqual(self.db.execute(rows).fetchall(), [('eligible', 0, None)])
        with self.assertRaises(ValueError):
            self.change('eligible', True, 999)
