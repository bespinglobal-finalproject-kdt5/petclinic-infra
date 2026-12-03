import json
import os
from pathlib import Path
import unittest
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

import checkpoint as cp
from run import DB_ADDR, ORIGIN, Terraform, inspect_changes, recover


class RecoveryTests(unittest.TestCase):
    def change(self, actions, addr=DB_ADDR, **values):
        return [
            {
                "mode": "managed",
                "address": addr,
                "change": {"actions": actions, "before": {}, "after": values},
            }
        ]

    @patch.dict(os.environ, {"AWS_TF_VARS": ""})
    @patch("run.client")
    @patch.object(Terraform, "call", return_value="")
    def test_empty_rebuild_state_is_allowed_only_at_its_own_key(self, call, client):
        with TemporaryDirectory() as tmp:
            root = Terraform(Path(tmp), "rebuild")
            self.assertEqual(root.root.name, "aws-prod-rebuild")
            self.assertEqual(client.return_value.head_object.call_args.kwargs["Key"],
                             "petclinic/aws-prod/rebuild.tfstate")
            with self.assertRaisesRegex(ValueError, "empty"):
                Terraform(Path(tmp), "retained")
            self.assertEqual(client.return_value.head_object.call_args.kwargs["Key"],
                             "petclinic/aws-prod/retained.tfstate")

    def test_snapshot_required_on_create(self):
        for snapshot in (None, "wrong"):
            with self.assertRaises(ValueError):
                inspect_changes(
                    self.change(["create"], snapshot_identifier=snapshot), "expected"
                )
        self.assertTrue(
            inspect_changes(
                self.change(["create"], snapshot_identifier="expected"), "expected"
            )
        )

    def test_surviving_db_cannot_be_replaced(self):
        for action in (["delete"], ["create", "delete"], ["delete", "create"]):
            with self.assertRaises(ValueError):
                inspect_changes(
                    self.change(action, snapshot_identifier="expected"),
                    "expected",
                    True,
                )

    def test_only_explicit_edge_detachment(self):
        change = self.change(["delete"], addr=ORIGIN)
        with self.assertRaises(ValueError):
            inspect_changes(change, "expected")
        self.assertTrue(inspect_changes(change, "expected", True))
        with self.assertRaises(ValueError):
            inspect_changes(
                self.change(["delete"], addr="module.eks.aws_eks_cluster.this"),
                "expected",
                True,
            )

    def test_access_preparation_cannot_modify_surviving_db(self):
        change = self.change(["update"], backup_retention_period=7)
        change[0]["change"]["before"] = {"backup_retention_period": 0}
        with self.assertRaises(ValueError):
            inspect_changes(change, "snapshot", protect_database=True)

    @patch.dict(os.environ, {"RDS_MASTER_PASSWORD": "fixture"})
    @patch("run.old_origin_arn")
    @patch("run.fingerprint", return_value="newer-data")
    @patch("run.waf_id", return_value=None)
    @patch(
        "run.database",
        return_value={
            "DBInstanceStatus": "available",
            "Endpoint": {"Address": "existing"},
        },
    )
    @patch("run.sp.run")
    @patch("run.check_images")
    def test_divergent_db_stops_before_foundation_and_cutover(
        self, images, git, db, waf, fingerprint, old_origin
    ):
        point = {
            "id": "checkpoint",
            "snapshot": "snapshot",
            "images": {},
            "charts": {},
            "site": {},
            "kube_revision": "f" * 40,
            "table_hash": "older-data",
        }
        store, tf = Mock(), Mock()
        store.load.return_value = point
        tf.outputs.return_value = {"management_instance_id": "management"}
        with self.assertRaisesRegex(ValueError, "Surviving DB differs"):
            recover(store, tf, Path("."), "restore")
        tf.stage.assert_called_once()
        self.assertTrue(tf.stage.call_args.kwargs["protect_database"])
        self.assertEqual(
            tf.stage.call_args.kwargs["targets"],
            ["module.seoul_vpc2", "module.connectivity"],
        )
        fingerprint.assert_called_once_with("management", "existing")
        store.restore_site.assert_not_called()
        old_origin.assert_not_called()

    def test_preserve_db_settings(self):
        change = self.change(["update"], username="another-admin")
        change[0]["change"]["before"] = {"username": "petclinic"}
        with self.assertRaises(ValueError):
            inspect_changes(change, "expected")

    @patch("checkpoint.fetch")
    def test_proof_checks_data_and_ignores_array_order(self, fetch):
        def proof(pets):
            fetch.return_value = (
                json.dumps({"id": 1, "lastName": "test", "pets": pets}).encode(),
                "application/json",
            )
            return cp.proof("http://localhost", 1)

        previous = proof([{"id": 10}, {"id": 11}])
        self.assertEqual(previous, proof([{"id": 11}, {"id": 10}]))
        self.assertNotEqual(previous, proof([{"id": 11}]))
        fetch.return_value = (b'{"id":2,"lastName":"other"}', "application/json")
        with self.assertRaises(ValueError):
            cp.proof("http://localhost", 1)

    def test_publish_entry_last_and_preserve_headers(self):
        store = object.__new__(cp.Store)
        store.s3 = Mock()
        store.read = Mock(return_value=b"release")
        objects = {
            key: {"headers": {"ContentType": mime}}
            for key, mime in [
                ("index.html", "text/html"),
                ("app.js", "text/javascript"),
            ]
        }
        store.restore_site(objects)
        writes = [c.kwargs for c in store.s3.put_object.call_args_list]
        self.assertEqual([r["Key"] for r in writes], ["app.js", "index.html"])
        self.assertEqual(writes[-1]["ContentType"], "text/html")

    def test_latest_uses_only_completed_markers(self):
        store = object.__new__(cp.Store)
        store.bucket = "recovery"
        store.s3 = Mock()
        store.s3.get_paginator.return_value.paginate.return_value = [{"Contents": []}]
        with self.assertRaisesRegex(ValueError, "completed checkpoint"):
            store.load("latest")

    @patch("checkpoint.client")
    def test_reject_snapshot_from_a_different_instance(self, client):
        id_ = "pc-20261201-123456-123-1"
        arn = f"arn:aws:rds:{cp.REGION}:{cp.ACCOUNT}:snapshot:{id_}"
        db = {
            "Status": "available",
            "SnapshotType": "manual",
            "DBInstanceIdentifier": cp.DB,
            "Engine": "postgres",
            "Encrypted": True,
            "DBSnapshotIdentifier": id_,
            "DBSnapshotArn": arn,
            "DbiResourceId": "other",
        }
        client.return_value.describe_db_snapshots.return_value = {"DBSnapshots": [db]}
        point = {"id": id_, "snapshot": arn, "source_db_resource_id": "source"}
        with self.assertRaises(ValueError):
            cp.validate_snapshot(point)
        db["DbiResourceId"] = "source"
        cp.validate_snapshot(point)
