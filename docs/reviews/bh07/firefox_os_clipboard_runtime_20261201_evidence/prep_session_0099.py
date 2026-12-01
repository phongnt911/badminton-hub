"""One-off LOCAL prep (owner-approved 01/12/2026): bring seed session 0099 on the bh07-android stack to the
13/11 copy/QR state via the app's own RPCs as Owner A: start -> attendance present x2 -> finalize -> complete,
then record Member A cash payment 100000. Run from repo root. Prints only states/codes, never receiver values."""
import json, subprocess, sys, uuid

DB = 'bh07-android-db'
SID = '10000000-0000-4000-8000-000000000099'
P_MEMBER = '30000000-0000-4000-8000-000000000091'
P_GUEST = '30000000-0000-4000-8000-000000000092'


def psql(sql):
    r = subprocess.run(['docker', 'exec', '-i', DB, 'psql', '-X', '-U', 'postgres', '-d', 'postgres', '-v', 'ON_ERROR_STOP=1', '-t', '-A'],
                       input=sql, text=True, capture_output=True, encoding='utf-8')
    if r.returncode != 0:
        print('SQL_FAIL', ascii(r.stderr[:500]))
        sys.exit(1)
    return r.stdout


def as_user(email, call):
    out = psql(f"""BEGIN;
DO $$ BEGIN PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',(SELECT id FROM auth.users WHERE email='{email}'),'role','authenticated')::text,true); END $$;
SELECT {call};
COMMIT;""")
    lines = [l for l in out.splitlines() if l.startswith('{') or l.startswith('[')]
    return json.loads(lines[-1]) if lines else None


def state():
    return json.loads(psql(f"SELECT json_build_object('lifecycle',lifecycle,'version',version,'biv',billing_input_version) FROM sessions WHERE id='{SID}';").strip())


s = state(); print('before', s)
assert s['lifecycle'] == 'published', 'unexpected starting lifecycle'
as_user('ownera@example.test', f"public.start_session('{SID}','{uuid.uuid4()}')"); print('started', state())
for p in (P_MEMBER, P_GUEST):
    as_user('ownera@example.test', f"public.record_attendance('{SID}','{p}','present','{uuid.uuid4()}')")
att = psql(f"SELECT string_agg(display_name||':'||attendance_status||':'||registration_status, ',' ORDER BY display_name) FROM session_players WHERE session_id='{SID}';").strip()
print('attendance', att)
s = state()
as_user('ownera@example.test', f"public.finalize_session_charges('{SID}',{s['version']},{s['biv']},NULL,'{uuid.uuid4()}')"); s = state(); print('finalized', s)
as_user('ownera@example.test', f"public.complete_session('{SID}',{s['version']},'{uuid.uuid4()}')"); print('completed', state())
as_user('ownera@example.test', f"public.record_cash_payment('{P_MEMBER}',100000,NULL,'{uuid.uuid4()}')"); print('member_cash_recorded')
fin = psql(f"""SELECT json_agg(json_build_object('player',sp.display_name,'due',c.amount_vnd)) FROM session_players sp
 LEFT JOIN LATERAL (SELECT * FROM public.player_charge_snapshot(sp.id)) c ON true WHERE sp.session_id='{SID}';""")
print('charge_snapshot_rows', fin.strip()[:300])
