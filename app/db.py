"""PostgreSQL storage for users and transactions."""
import hashlib
import hmac
import os

from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    email          TEXT PRIMARY KEY,
    full_name      TEXT NOT NULL,
    password_hash  TEXT NOT NULL,
    account_number TEXT NOT NULL,
    balance        NUMERIC(20, 2) NOT NULL CHECK (balance >= 0),
    currency       TEXT NOT NULL,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS transactions (
    seq          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    id           TEXT NOT NULL UNIQUE,
    owner        TEXT NOT NULL REFERENCES users (email),
    type         TEXT NOT NULL CHECK (type IN ('credit', 'debit')),
    description  TEXT NOT NULL,
    amount       NUMERIC(20, 2) NOT NULL CHECK (amount > 0),
    currency     TEXT NOT NULL,
    counterparty TEXT NOT NULL,
    status       TEXT NOT NULL,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS transactions_owner_seq ON transactions (owner, seq DESC);
"""

# Each "with pool.connection()" block is one database transaction:
# it commits at the end, or rolls back everything if an error is raised.
pool = ConnectionPool(
    os.environ.get("DATABASE_URL", ""),
    min_size=1,
    max_size=10,
    timeout=10,
    kwargs={"row_factory": dict_row},
    check=ConnectionPool.check_connection,
    open=False,
)


def connect():
    """Open the pool and create any missing tables. Raises if the database is unreachable."""
    pool.open(wait=True, timeout=20)
    with pool.connection() as conn:
        conn.execute(SCHEMA)


def _scrypt(password: str, salt: bytes) -> bytes:
    return hashlib.scrypt(password.encode(), salt=salt, n=2**14, r=8, p=5)


def hash_password(password: str) -> str:
    salt = os.urandom(16)
    return f"{salt.hex()}${_scrypt(password, salt).hex()}"


def verify_password(password: str, stored: str) -> bool:
    salt, digest = stored.split("$")
    return hmac.compare_digest(_scrypt(password, bytes.fromhex(salt)).hex(), digest)
