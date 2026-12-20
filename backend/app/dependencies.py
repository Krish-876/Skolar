"""App-service dependencies. Auth lives in shared.auth; re-exported here."""

import os

from dotenv import load_dotenv
from supabase import Client, create_client

from shared.auth import (  # noqa: F401  (re-exports)
    get_current_profile,
    get_current_user_id,
    rate_limit,
    require_roles,
    require_same_user,
)

load_dotenv()

SUPABASE_URL = os.getenv("SUPABASE_URL")
SUPABASE_KEY = os.getenv("SUPABASE_KEY")

if not SUPABASE_URL or not SUPABASE_KEY:
    raise ValueError("SUPABASE_URL and SUPABASE_KEY environment variables must be set.")

supabase: Client = create_client(SUPABASE_URL, SUPABASE_KEY)
