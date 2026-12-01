"""Compare logical application data without exporting row contents to the runner."""

import hashlib
import json
import os
import time

import psycopg
from psycopg import sql

from cluster import forwarding, port, wait_management


def fingerprint(instance, endpoint):
    wait_management(instance)
    local = port()
    params = {
        "host": [endpoint],
        "portNumber": ["5432"],
        "localPortNumber": [str(local)],
    }
    with forwarding(
        [
            "aws",
            "ssm",
            "start-session",
            "--target",
            instance,
            "--document-name",
            "AWS-StartPortForwardingSessionToRemoteHost",
            "--parameters",
            json.dumps(params),
        ]
    ) as tun:
        for _ in range(30):
            if tun.poll() is not None:
                raise RuntimeError("SSM database tunnel stopped")
            try:
                connection = psycopg.connect(
                    dbname="petclinic",
                    user=os.environ["WAS_DB_USERNAME"],
                    password=os.environ["WAS_DB_PASSWORD"],
                    host=endpoint,
                    hostaddr="127.0.0.1",
                    port=local,
                    connect_timeout=5,
                    sslmode="verify-full",
                    sslrootcert=os.environ["RDS_CA_BUNDLE"],
                )
                break
            except psycopg.OperationalError:
                time.sleep(2)
        else:
            raise RuntimeError("Private PostgreSQL TLS connection failed")
        with connection:
            return hash_database(connection)


def hash_database(connection):
    connection.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY")
    connection.execute("SET LOCAL row_security = off")
    connection.execute("SET LOCAL TIME ZONE 'UTC'")
    connection.execute("SET LOCAL DateStyle TO ISO, YMD")
    tables = connection.execute("""
        SELECT n.nspname, c.relname FROM pg_class c
        JOIN pg_namespace n ON c.relnamespace = n.oid
        WHERE c.relkind IN ('r','p') AND n.nspname <> 'information_schema'
          AND n.nspname !~ '^pg_' AND n.nspname <> 'rdsadmin'
        ORDER BY n.nspname COLLATE "C", c.relname COLLATE "C"
    """).fetchall()
    if not {"owners", "pets", "visits", "vets"}.issubset({name for _, name in tables}):
        raise ValueError("PetClinic clinical tables missing")
    total = hashlib.sha256()
    for schema, table in tables:
        total.update(json.dumps([schema, table]).encode() + b"\n")
        query = sql.SQL("""
            SELECT sha256(convert_to(to_jsonb(r)::text, 'UTF8')) AS row_hash
            FROM ONLY {}.{} AS r ORDER BY row_hash
        """).format(sql.Identifier(schema), sql.Identifier(table))
        with connection.cursor(name="recovery_fingerprint") as rows:
            rows.execute(query)
            for (row_hash,) in rows:
                total.update(bytes(row_hash))
    return total.hexdigest()
