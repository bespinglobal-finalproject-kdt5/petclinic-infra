import os
import unittest

import psycopg

from data_check import hash_database


@unittest.skipUnless(
    os.getenv("RECOVERY_TEST_PG"), "CI provides an isolated PostgreSQL 16"
)
class DatabaseHashTest(unittest.TestCase):
    def test_all_tables_and_duplicates_are_checked(self):
        dsn = os.environ["RECOVERY_TEST_PG"]
        with psycopg.connect(dsn) as c:
            for table in ("owners", "pets", "visits", "vets"):
                c.execute(f"CREATE TABLE {table} (id int)")
            c.execute("INSERT INTO pets VALUES (2), (1), (2)")

        def current():
            with psycopg.connect(dsn) as c:
                return hash_database(c)

        first = current()
        with psycopg.connect(dsn) as c:
            c.execute("TRUNCATE pets")
            c.execute("INSERT INTO pets VALUES (2), (2), (1)")
        self.assertEqual(first, current())
        with psycopg.connect(dsn) as c:
            c.execute("INSERT INTO visits VALUES (3)")
        self.assertNotEqual(first, current())
