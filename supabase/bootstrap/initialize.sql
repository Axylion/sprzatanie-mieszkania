-- New installations only. Run separately after the schema baseline.
BEGIN;
LOCK TABLE g19_private.rooms, g19_private.chat_revision,
  g19_private.private_periods, g19_private.private_current_period,
  g19_private.private_chat_settings IN SHARE ROW EXCLUSIVE MODE;

DO $bootstrap$
BEGIN
  IF EXISTS (SELECT FROM g19_private.rooms)
     OR EXISTS (SELECT FROM g19_private.chat_revision)
     OR EXISTS (SELECT FROM g19_private.private_periods)
     OR EXISTS (SELECT FROM g19_private.private_current_period)
     OR EXISTS (SELECT FROM g19_private.private_chat_settings) THEN
    RAISE EXCEPTION 'Bootstrap requires a newly initialized empty application schema';
  END IF;
END
$bootstrap$;

INSERT INTO g19_private.rooms (room) SELECT generate_series(1, 4);
INSERT INTO g19_private.chat_revision (singleton, version) VALUES (true, 0);
INSERT INTO g19_private.private_periods (room) SELECT room FROM g19_private.rooms;
INSERT INTO g19_private.private_current_period (room, period_id)
  SELECT room, id FROM g19_private.private_periods;
INSERT INTO g19_private.private_chat_settings (singleton, enabled) VALUES (true, false);
COMMIT;
