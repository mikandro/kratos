DROP INDEX session_devices_identity_id_nid_created_at_idx ON session_devices;
ALTER TABLE session_devices DROP COLUMN latitude;
ALTER TABLE session_devices DROP COLUMN longitude;
