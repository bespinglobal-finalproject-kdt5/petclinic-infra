"""운영 변경 없이 데이터 불일치/업무 실행/원격 중단 게이트를 검증한다."""
import copy
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

ROOT = Path(__file__).parent
spec = importlib.util.spec_from_file_location("db_dr", ROOT/"db_dr.py")
dr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dr)


def snapshots():
    tables = {t: {"count": 1, "sha256": "same"} for t in dr.TABLES}
    aws = {"identity": {"user": "petclinic"}, "tables": tables, "workloads": {"was-blue": {"desired": 0, "ready": 0},
            "was-green": {"desired": 0, "ready": 0}}, "client_sessions": [],
           "prepared_transactions": 0,
           "publications": [{"pubname": "petclinic_pub", "pubinsert": True,
                             "pubupdate": True, "pubdelete": True}],
           "publication_tables": [{"schemaname": "public", "tablename": t} for t in dr.TABLES],
           "replication": [{"usename": "petclinic_azure", "state": "streaming"}]}
    azure = {"tables": copy.deepcopy(tables), "subscription": {"subenabled": True,
             "subpublications": ["petclinic_pub"]}, "relations": [
                 {"schema": "public", "table": t, "state": "r"} for t in dr.TABLES],
             "workers": 1, "origin": {"external_id": "pg_24868"},
             "errors": {"apply_error_count": 2, "sync_error_count": 0}}
    return aws, azure


class Gates(unittest.TestCase):
    def test_equal_counts_but_changed_row_hash_blocks(self):
        aws, azure = snapshots()
        azure["tables"]["owners"]["sha256"] = "different"
        with self.assertRaisesRegex(dr.Blocked, "owners"):
            dr.validate(aws, azure, operations=True)

    def test_was_restart_does_not_replace_database_fence_verification(self):
        aws, azure = snapshots()
        aws["workloads"]["was-blue"]["desired"] = 2
        dr.validate(aws, azure)
        dr.validate(aws, azure, operations=True)

    def test_idle_clients_and_prepared_transactions_block(self):
        for field, value in (("client_sessions", [{"state": "idle"}]),
                             ("prepared_transactions", 1)):
            with self.subTest(field=field):
                aws, azure = snapshots()
                aws[field] = value
                with self.assertRaises(dr.Blocked):
                    dr.validate(aws, azure, operations=True)

    def test_missing_relation_or_unready_table_blocks(self):
        for mode in ("missing", "unready"):
            aws, azure = snapshots()
            if mode == "missing":
                azure["relations"].pop()
            else:
                azure["relations"][0]["state"] = "d"
            with self.assertRaises(dr.Blocked):
                dr.validate(aws, azure, operations=True)

    def test_historical_errors_do_not_require_erasing_counters(self):
        dr.validate(*snapshots(), operations=True)

    def test_pause_action_is_passed_to_azure_without_keyword_collision(self):
        class Args:
            events = []
        cloud = dr.Cloud(Args())
        with patch.object(cloud, "az", return_value={"value": [{"message": '{"ok":true}'}]}) as az:
            self.assertEqual(cloud.target(action="pause", operations_attested=True), {"ok": True})
            script = az.call_args.args[-1]
            self.assertIn("PETCLINIC_DB_DR", script)


if __name__ == "__main__":
    unittest.main()
