"""Run against a disposable, socket-only PostgreSQL 17 fixture with the baseline."""
import os
from pathlib import Path
import subprocess

socket = Path(os.environ["G19_FIXTURE_SOCKET"]).resolve()
if not socket.is_relative_to("/tmp"):
    raise SystemExit("Expected a fixture socket under /tmp")
command = [
    os.environ["G19_FIXTURE_PSQL"], "-X", "-qAt", "-v", "ON_ERROR_STOP=1",
    "-h", str(socket), "-p", os.environ["G19_FIXTURE_PORT"], "-d", "push_fixture",
]


def query(sql):
    return subprocess.check_output(command, input=sql, text=True, timeout=10).strip()


source = Path(__file__).with_name("automatic-duty-push.sql").read_text()
setup = source[source.index("begin;\ncreate function"):source.index("select public.g19_db_notification_tick(false);")]
query("""
do $$
begin
  if current_setting('listen_addresses') <> '' or exists(select from g19_private.rooms) then
    raise exception 'Expected an empty local-only baseline';
  end if;
end;
$$;
""" + setup + """
insert into g19_private.push_subscriptions(device_id,endpoint,p256dh,auth,categories,enabled_at)
select id,'https://fcm.googleapis.com/fcm/send/synthetic','synthetic','synthetic',
       array['duties'],now()-interval '1 hour' from g19_private.devices;
commit;
""")

with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as first:
    first.stdin.write("""
begin;
set local fixture.time='2026-12-11 13:00Z';
select public.g19_db_notification_tick(true);
select jsonb_array_length(public.g19_push_take());
""")
    first.stdin.flush()
    assert first.stdout.readline().strip() == ""
    assert first.stdout.readline().strip() == "1"
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as second:
        second.stdin.write("""
select jsonb_array_length(public.g19_push_take());
set fixture.time='2026-12-11 13:00Z';
select 'ready';
select public.g19_db_notification_tick(true);
""")
        second.stdin.flush()
        assert second.stdout.readline().strip() == "0"
        assert second.stdout.readline().strip() == "ready"
        first.stdin.write("commit;\n")
        assert first.communicate(timeout=5)[0].strip() == ""
        second.communicate(timeout=5)
        assert first.returncode == second.returncode == 0

assert query("select (select count(*) from g19_private.notification_inbox) || ':' || "
             "(select count(*) from g19_private.push_delivery);") == "1:1"
print("PASS: concurrent claim skips locked row; overlapping ticks persist one inbox and one lease")
