ALTER TABLE session_devices ADD COLUMN latitude DOUBLE PRECISION NULL;
ALTER TABLE session_devices ADD COLUMN longitude DOUBLE PRECISION NULL;
CREATE INDEX session_devices_identity_id_nid_created_at_idx ON session_devices (identity_id, nid, created_at DESC) WHERE identity_id IS NOT NULL;
