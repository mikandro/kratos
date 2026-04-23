DROP INDEX IF EXISTS session_devices_identity_id_nid_created_at_idx;
ALTER TABLE session_devices DROP COLUMN IF EXISTS latitude;
ALTER TABLE session_devices DROP COLUMN IF EXISTS longitude;
