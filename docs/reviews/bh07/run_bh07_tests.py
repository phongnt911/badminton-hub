"""Runner DB BH-07A: complete/lịch sử/tổng kết/công nợ sau complete.

Chạy trên PostgreSQL cô lập như runner BH-06 (docker exec vào container test, mặc định
`bh02-test-postgres`, đổi bằng BH02_TEST_CONTAINER). Tạo hai DB timestamp CLEAN + LEGACY,
áp toàn bộ supabase/migrations, fixture giả. Không có connection string remote.
SET ROLE + auth stub không thay cho HTTP/PostgREST/JWT thật.
"""
import subprocess, json, datetime, sys, os, uuid, hashlib
from pathlib import Path

sys.stdout.reconfigure(encoding='utf-8')

ROOT = Path(__file__).resolve().parent
REPO_ROOT = ROOT.parents[2]
CONTAINER = os.environ.get('BH02_TEST_CONTAINER', 'bh02-test-postgres')

stamp = datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%d%H%M%S')
CLEAN = 'bh07_clean_' + stamp
LEGACY = 'bh07_legacy_' + stamp


def sql(db, query):
    return subprocess.run(
        ['docker', 'exec', '-i', CONTAINER, 'psql', '-X', '-q', '-A', '-t',
         '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', db],
        input=query, text=True, encoding='utf-8', capture_output=True
    )


def must(db, query, label):
    r = sql(db, query)
    if r.returncode != 0:
        raise RuntimeError(f"{label}: {r.stderr.strip()}")
    return r.stdout.strip()


def uid(n):
    return '00000000-0000-0000-0000-' + f'{n:012d}'


def q(n):
    return "'" + uid(n) + "'"


def iso(days=1, hours=0, minutes=0):
    return (datetime.datetime.now(datetime.timezone.utc)
            + datetime.timedelta(days=days, hours=hours, minutes=minutes)).isoformat()


def newreq():
    return str(uuid.uuid4())


def user_exec(db, actor_uid, query, role='authenticated'):
    sub = uid(actor_uid) if isinstance(actor_uid, int) else (actor_uid or '')
    return sql(db, f"""BEGIN;
SET LOCAL ROLE {role};
DO $$ BEGIN PERFORM set_config('request.jwt.claim.sub', '{sub}', true); END $$;
{query}
COMMIT;
""")


def must_user(db, actor_uid, query, label, role='authenticated'):
    r = user_exec(db, actor_uid, query, role=role)
    if r.returncode != 0:
        raise RuntimeError(f"{label}: {r.stderr.strip()}")
    lines = [line.strip() for line in r.stdout.splitlines() if line.strip()]
    return lines[-1] if lines else ''


def must_json(db, actor_uid, query, label):
    return json.loads(must_user(db, actor_uid, query, label))


def expect_error(result, *needles):
    return result.returncode != 0 and any(n in result.stderr for n in needles)


print(f"Khởi tạo cơ sở dữ liệu kiểm thử BH-07: {CLEAN} và {LEGACY}...")

setup_auth = """
CREATE SCHEMA IF NOT EXISTS auth;
CREATE TABLE IF NOT EXISTS auth.users(id uuid primary key, email text, raw_user_meta_data jsonb);
CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
GRANT USAGE ON SCHEMA auth TO anon, authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO anon, authenticated;
"""

all_migrations = '\n'.join(
    p.read_text(encoding='utf-8')
    for p in sorted((REPO_ROOT / 'supabase/migrations').glob('*.sql'))
)

# Dữ liệu demo cũ trước migration v1.1 (đường nâng cấp).
legacy_schema = """
CREATE TABLE public.venues(id uuid primary key default gen_random_uuid(), name text not null, address text not null, area text not null, phone_number text, court_count int default 4, price_range text, image_url text, map_url text, created_at timestamptz default now());
CREATE TABLE public.sessions(id uuid primary key default gen_random_uuid(), venue_name text not null, play_date date not null, start_time time not null, end_time time not null, max_slots int default 6, joined_count int default 1, estimated_cost int default 40000, level_requirement text, contact_phone text, status text default 'open', created_at timestamptz default now());
CREATE TABLE public.session_players(id uuid primary key default gen_random_uuid(), session_id uuid references public.sessions(id) on delete cascade, player_name text not null, phone_number text, has_arrived bool default false, has_paid bool default false, created_at timestamptz default now());
INSERT INTO public.venues(name, address, area) VALUES ('Sân legacy', '1 Legacy', 'Nha Trang');
"""

for db in [CLEAN, LEGACY]:
    must('postgres', f'DROP DATABASE IF EXISTS {db};', f'Xoá DB cũ {db}')
    must('postgres', f'CREATE DATABASE {db};', f'Tạo DB {db}')
    must(db, setup_auth, 'Setup auth stub')
must(LEGACY, legacy_schema, 'Tạo legacy schema')
for db in [CLEAN, LEGACY]:
    must(db, all_migrations, 'Chạy toàn bộ migrations')
print("Chuỗi migrations đã áp dụng thành công trên cả CLEAN và LEGACY.")

results = []


def run_test(db, name, fn):
    label = f"[{'clean' if db == CLEAN else 'legacy'}] {name}"
    try:
        fn()
        results.append({'name': label, 'status': 'PASS'})
        print(f"PASS: {label}")
    except Exception as e:
        results.append({'name': label, 'status': 'FAIL', 'error': str(e)})
        print(f"FAIL: {label} -> {e}")


# Vai trò fixture:
#  1 owner CLB/host buổi, 2 host CLB (không quản lý buổi người khác), 3 treasurer CLB,
#  4 member CLB không tham gia, 5/6/7 người chơi, 8 người ngoài,
#  9 cohost buổi (quản lý, không tài chính), 10 finance staff buổi.
def run_suite(db):
    S = {}
    must(db, '\n'.join(
        f"INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES ({q(n)}, 'u{n}@example.invalid', "
        f"jsonb_build_object('display_name', 'User {n}')) ON CONFLICT (id) DO NOTHING;"
        for n in range(1, 13)), 'Seed auth users')
    S['venue'] = must(db, """
      INSERT INTO public.venues(name, address, area, phone_number, court_count, status)
      VALUES ('Sân BH07', '7 Trần Phú', 'Nha Trang', '0900000007', 6, 'active') RETURNING id;
    """, 'venue')
    club = must(db, f"""
      INSERT INTO public.clubs(owner_user_id, name, visibility, status)
      VALUES ({q(1)}, 'CLB BH07', 'public', 'active') RETURNING id;
    """, 'club')
    must(db, f"""
      INSERT INTO public.club_members(club_id, user_id, display_name, role, status, joined_at) VALUES
        ('{club}', {q(1)}, 'Owner', 'owner', 'active', now()),
        ('{club}', {q(2)}, 'HostOnly', 'host', 'active', now()),
        ('{club}', {q(3)}, 'Treasurer', 'treasurer', 'active', now()),
        ('{club}', {q(4)}, 'Member', 'member', 'active', now());
      INSERT INTO public.club_bank_accounts(club_id, bank_code, account_number, account_name, status)
      VALUES ('{club}', '970436', '0000000007', 'CLB BH07 TEST', 'active');
    """, 'members')
    S['club'] = club

    def create(actor, title, *, days=1, fee_mode='split_actual', club_link=True, capacity=12):
        club_sql = f"'{club}'::uuid" if club_link else 'NULL'
        fee = "p_member_fee_vnd=>50000, p_guest_fee_vnd=>70000, " if fee_mode == 'fixed' else ''
        res = must_json(db, actor,
            f"SELECT public.create_session(p_venue_id=>'{S['venue']}'::uuid, p_title=>'{title}', "
            f"p_starts_at=>'{iso(days)}', p_ends_at=>'{iso(days, 2)}', p_capacity=>{capacity}, "
            f"p_court_count=>2, p_club_id=>{club_sql}, p_visibility=>'unlisted', "
            f"p_approval_mode=>'auto_confirm', p_fee_mode=>'{fee_mode}', {fee}"
            f"p_request_id=>'{newreq()}');", f'create {title}')
        sid = res['id']
        must_user(db, actor, f"SELECT public.set_session_lifecycle('{sid}'::uuid, 'publish', '{newreq()}');", 'publish')
        return sid

    def join(actor, sid):
        return must_json(db, actor, f"SELECT public.request_join_session('{sid}'::uuid, NULL, '{newreq()}');", 'join')['player_id']

    def start(sid, actor=1):
        must_user(db, actor, f"SELECT public.start_session('{sid}'::uuid, '{newreq()}');", 'start')

    def attend(sid, player, att='present', actor=1):
        must_user(db, actor, f"SELECT public.record_attendance('{sid}'::uuid, '{player}'::uuid, '{att}', '{newreq()}');", 'attend')

    def expense(sid, amount, actor=1):
        must_user(db, actor, f"SELECT public.post_session_expense('{sid}'::uuid, 'court', 'Tiền sân', {amount}, '{newreq()}');", 'expense')

    def version(sid):
        return must(db, f"SELECT version FROM public.sessions WHERE id='{sid}';", 'version')

    def finalize(sid, actor=1, reason=None):
        b = must(db, f"SELECT billing_input_version FROM public.sessions WHERE id='{sid}';", 'biv')
        r = f"'{reason}'" if reason else 'NULL'
        return must_json(db, actor,
            f"SELECT public.finalize_session_charges('{sid}'::uuid, {version(sid)}::bigint, {b}::bigint, {r}, '{newreq()}');", 'finalize')

    def complete_sql(sid, v, req):
        return f"SELECT public.complete_session('{sid}'::uuid, {v}::bigint, '{req}');"

    def complete(sid, actor=1):
        return must_json(db, actor, complete_sql(sid, version(sid), newreq()), 'complete')

    def summary(sid, actor):
        return must_json(db, actor, f"SELECT public.get_session_summary('{sid}'::uuid);", 'summary')

    def history(actor, scope='history', limit=20, cursor=None, club_id=None):
        c_at = f"'{cursor['starts_at']}'::timestamptz" if cursor else 'NULL'
        c_id = f"'{cursor['id']}'::uuid" if cursor else 'NULL'
        cl = f"'{club_id}'::uuid" if club_id else 'NULL'
        return must_json(db, actor,
            f"SELECT public.list_session_history('{scope}', {cl}, {limit}, {c_at}, {c_id});", 'history')

    def count(query):
        return int(must(db, query, 'count'))

    def audit_count(sid, action):
        return count(f"SELECT count(*) FROM public.audit_events WHERE session_id='{sid}' AND action='{action}';")

    # Buổi chuẩn: split 300k cho 3 người present (5,6,7), sẵn sàng complete.
    def ready_session(title, *, club_link=True):
        sid = create(1, title, club_link=club_link)
        players = [join(a, sid) for a in (5, 6, 7)]
        start(sid)
        for p in players:
            attend(sid, p)
        expense(sid, 300000)
        finalize(sid)
        return sid, players

    T = lambda name, fn: run_test(db, name, fn)

    # ------------------------------------------------------------------ ACL
    def t_anon_acl():
        for stmt in ["SELECT public.list_session_history();",
                     f"SELECT public.get_session_summary('{uid(99)}'::uuid);"]:
            r = user_exec(db, None, stmt, role='anon')
            assert expect_error(r, 'permission denied'), f"anon phải bị từ chối: {stmt} {r.stderr}"
        for stmt in ["SELECT public.list_session_history();",
                     f"SELECT public.get_session_summary('{uid(99)}'::uuid);"]:
            r = user_exec(db, None, stmt)
            assert expect_error(r, 'UNAUTHENTICATED'), f"authenticated không sub phải UNAUTHENTICATED: {r.stderr}"
        acl = must(db, """SELECT string_agg(p.proname || ':' || has_function_privilege('anon', p.oid, 'EXECUTE')::text, ',' ORDER BY p.proname)
                          FROM pg_proc p WHERE p.pronamespace='public'::regnamespace
                          AND p.proname IN ('list_session_history','get_session_summary');""", 'acl')
        assert acl == 'get_session_summary:false,list_session_history:false', acl
    T("ACL: anon không EXECUTE list_session_history/get_session_summary; thiếu sub ⇒ UNAUTHENTICATED", t_anon_acl)

    # ------------------------------------------------------------------ complete gate
    def t_complete_permissions():
        sid, _ = ready_session('CompletePerm')
        v = version(sid)
        for actor, needle in [(None, 'UNAUTHENTICATED'), (8, 'FORBIDDEN'), (5, 'FORBIDDEN'),
                              (3, 'FORBIDDEN'), (2, 'FORBIDDEN'), (4, 'FORBIDDEN')]:
            r = user_exec(db, actor, complete_sql(sid, v, newreq()))
            assert expect_error(r, needle), f"actor {actor} phải {needle}: {r.stderr}"
        r = user_exec(db, None, complete_sql(sid, v, newreq()), role='anon')
        assert expect_error(r, 'permission denied'), r.stderr
        assert must(db, f"SELECT lifecycle FROM public.sessions WHERE id='{sid}';", 'lc') == 'in_progress'
        assert audit_count(sid, 'SESSION_COMPLETED') == 0
        must(db, f"INSERT INTO public.session_staff(session_id, user_id, role) VALUES ('{sid}', {q(9)}, 'cohost');", 'cohost')
        res = must_json(db, 9, complete_sql(sid, v, newreq()), 'cohost complete')
        assert res['lifecycle'] == 'completed', res
    T("Complete: anon/không đăng nhập/người ngoài/người chơi/treasurer/host CLB khác bị chặn; cohost buổi được phép", t_complete_permissions)

    def t_complete_billing_gate():
        sid = create(1, 'CompleteGate')
        p = join(5, sid)
        start(sid)
        attend(sid, p)
        r = user_exec(db, 1, complete_sql(sid, version(sid), newreq()))
        assert expect_error(r, 'BILLING_NOT_FINALIZED'), r.stderr
        finalize(sid)  # buổi miễn phí: revision current charges 0
        # Đổi điểm danh sau chốt làm bản chốt stale.
        attend(sid, p, 'no_show')
        assert must(db, f"SELECT public.session_billing_state('{sid}');", 'bs') == 'stale'
        r = user_exec(db, 1, complete_sql(sid, version(sid), newreq()))
        assert expect_error(r, 'BILLING_STALE'), r.stderr
        assert must(db, f"SELECT lifecycle FROM public.sessions WHERE id='{sid}';", 'lc') == 'in_progress'
        assert audit_count(sid, 'SESSION_COMPLETED') == 0, 'lỗi gate không được ghi audit'
        attend(sid, p, 'present')
        finalize(sid, reason='điểm danh lại')
        res = complete(sid)
        assert res['lifecycle'] == 'completed'
    T("Complete: chưa chốt ⇒ BILLING_NOT_FINALIZED, stale ⇒ BILLING_STALE (rollback, không audit); free current được phép", t_complete_billing_gate)

    def t_complete_with_debt():
        sid, players = ready_session('CompleteDebt')
        before = summary(sid, 1)['finance']
        assert before['outstanding_total_vnd'] == 300000, before
        res = complete(sid)
        assert res['lifecycle'] == 'completed'
        after = summary(sid, 1)['finance']
        for k in ('amount_due_total_vnd', 'total_paid_vnd', 'outstanding_total_vnd', 'unpaid_player_count'):
            assert after[k] == before[k], f"{k}: {before[k]} -> {after[k]}"
        assert after['billing_state'] == 'current', after
        assert count(f"SELECT count(*) FROM public.charge_revisions WHERE session_id='{sid}' AND status='active';") == 1
    T("Complete: còn nợ vẫn complete; công nợ/revision giữ nguyên sau complete", t_complete_with_debt)

    def t_complete_idempotency():
        sid, _ = ready_session('CompleteRetry')
        v = version(sid)
        req = newreq()
        r1 = must_json(db, 1, complete_sql(sid, v, req), 'complete 1')
        r2 = must_json(db, 1, complete_sql(sid, v, req), 'complete replay')
        assert r1 == r2, 'replay cùng key phải trả cùng kết quả'
        assert audit_count(sid, 'SESSION_COMPLETED') == 1
        assert version(sid) == str(int(v) + 1), 'replay không tăng version lần hai'
        r = user_exec(db, 1, complete_sql(sid, int(v) + 5, req))
        assert expect_error(r, 'IDEMPOTENCY_CONFLICT'), r.stderr
        r = user_exec(db, 1, complete_sql(sid, version(sid), newreq()))
        assert expect_error(r, 'INVALID_STATE'), r.stderr
        sid2, _ = ready_session('CompleteVersion')
        r = user_exec(db, 1, complete_sql(sid2, int(version(sid2)) - 1, newreq()))
        assert expect_error(r, 'VERSION_CONFLICT'), r.stderr
        assert audit_count(sid2, 'SESSION_COMPLETED') == 0
        # Key của actor khác là không gian riêng: người ngoài dùng lại request_id không nhận kết quả replay.
        r = user_exec(db, 8, complete_sql(sid2, version(sid2), req))
        assert expect_error(r, 'FORBIDDEN'), r.stderr
    T("Complete: replay cùng key một kết quả/một audit; payload khác ⇒ IDEMPOTENCY_CONFLICT; version cũ ⇒ VERSION_CONFLICT", t_complete_idempotency)

    # ------------------------------------------------------------------ tài chính sau complete
    def t_payments_after_complete():
        sid, (p5, p6, p7) = ready_session('PayAfter')
        complete(sid)
        ledger0 = count(f"SELECT count(*) FROM public.club_transactions WHERE club_id='{club}';")
        # Người chơi báo đã chuyển khoản theo QR, host đối chiếu ngân hàng rồi xác nhận thủ công.
        pay = must_json(db, 5, f"SELECT public.submit_payment('{p5}'::uuid, 100000, 'bank_transfer', NULL, '{newreq()}');", 'submit')
        s_pending = summary(sid, 1)['finance']
        assert s_pending['pending_submitted_vnd'] == 100000 and s_pending['total_paid_vnd'] == 0, s_pending
        must_user(db, 1, f"SELECT public.confirm_payment('{pay['payment_id']}'::uuid, '{newreq()}');", 'confirm')
        must_user(db, 3, f"SELECT public.record_cash_payment('{p6}'::uuid, 40000, NULL, '{newreq()}');", 'cash')
        r = user_exec(db, 1, f"SELECT public.record_cash_payment('{p6}'::uuid, 70000, NULL, '{newreq()}');")
        assert expect_error(r, 'EXCEEDS'), f"thu dư phải bị chặn: {r.stderr}"
        rej = must_json(db, 7, f"SELECT public.submit_payment('{p7}'::uuid, 50000, 'bank_transfer', NULL, '{newreq()}');", 'submit7')
        must_user(db, 1, f"SELECT public.reject_payment('{rej['payment_id']}'::uuid, 'không thấy tiền', '{newreq()}');", 'reject')
        s = summary(sid, 1)['finance']
        assert (s['total_paid_vnd'], s['outstanding_total_vnd'], s['pending_submitted_vnd']) == (140000, 160000, 0), s
        assert count(f"SELECT count(*) FROM public.club_transactions WHERE club_id='{club}';") == ledger0 + 2, 'ledger: 2 income'
        must_user(db, 1, f"SELECT public.reverse_payment('{pay['payment_id']}'::uuid, 'chuyển nhầm', '{newreq()}');", 'reverse')
        r = user_exec(db, 1, f"SELECT public.reverse_payment('{pay['payment_id']}'::uuid, 'lần hai', '{newreq()}');")
        assert expect_error(r, 'INVALID_STATE'), r.stderr
        s = summary(sid, 1)['finance']
        assert (s['total_paid_vnd'], s['outstanding_total_vnd']) == (40000, 260000), s
        assert count(f"SELECT count(*) FROM public.club_transactions WHERE club_id='{club}';") == ledger0 + 3, 'ledger: +1 reversal'
        assert count(f"SELECT count(*) FROM public.payments p JOIN public.session_players sp ON sp.id=p.session_player_id WHERE sp.session_id='{sid}';") == 3, 'giữ lịch sử payment'
        assert must(db, f"SELECT lifecycle FROM public.sessions WHERE id='{sid}';", 'lc') == 'completed'
    T("Sau complete: submit→confirm, cash, reject, reverse hoạt động; chặn thu dư/đảo hai lần; lịch sử payment/ledger giữ nguyên", t_payments_after_complete)

    def t_inputs_locked_after_complete():
        sid, (p5, _, _) = ready_session('LockedAfter')
        complete(sid)
        biv = must(db, f"SELECT billing_input_version FROM public.sessions WHERE id='{sid}';", 'biv')
        r = user_exec(db, 1, f"SELECT public.post_session_expense('{sid}'::uuid, 'court', 'thêm', 1000, '{newreq()}');")
        assert expect_error(r, 'INVALID_STATE'), r.stderr
        r = user_exec(db, 1, f"SELECT public.record_attendance('{sid}'::uuid, '{p5}'::uuid, 'no_show', '{newreq()}');")
        assert expect_error(r, 'INVALID_STATE'), r.stderr
        assert must(db, f"SELECT billing_input_version FROM public.sessions WHERE id='{sid}';", 'biv2') == biv
        assert must(db, f"SELECT public.session_billing_state('{sid}');", 'bs') == 'current'
    T("Sau complete: chi phí/điểm danh bị chặn, billing giữ current (không stale giả)", t_inputs_locked_after_complete)

    # ------------------------------------------------------------------ tổng kết
    def t_summary_scopes():
        sid, (p5, p6, p7) = ready_session('SummaryScope')
        must(db, f"INSERT INTO public.session_staff(session_id, user_id, role) VALUES ('{sid}', {q(9)}, 'cohost'), ('{sid}', {q(10)}, 'finance');", 'staff')
        complete(sid)
        must_user(db, 1, f"SELECT public.record_cash_payment('{p5}'::uuid, 100000, NULL, '{newreq()}');", 'cash')
        for actor in (1, 3, 10):
            s = summary(sid, actor)
            f = s['finance']
            assert f is not None and len(f['players']) == 3, (actor, s)
            assert f['amount_due_total_vnd'] == 300000 and f['expenses_total_vnd'] == 300000, f
            assert sum(x['amount_due_vnd'] for x in f['players']) == f['active_revision']['allocation_total_vnd']
        s9 = summary(sid, 9)
        assert s9['can_manage'] and s9['finance'] is None, 'cohost không có quyền tài chính'
        s5 = summary(sid, 5)
        assert s5['finance'] is None, 'người chơi không thấy tiền người khác'
        mine = s5['my_registration']
        assert (mine['amount_due_vnd'], mine['total_paid_vnd'], mine['outstanding_vnd']) == (100000, 100000, 0), mine
        assert summary(sid, 6)['my_registration']['outstanding_vnd'] == 100000
        assert s5['attendance'] == {'confirmed_count': 3, 'present_count': 3, 'no_show_count': 0, 'not_checked_in_count': 0}, s5['attendance']
        for actor in (4, 8, 2):
            r = user_exec(db, actor, f"SELECT public.get_session_summary('{sid}'::uuid);")
            assert expect_error(r, 'FORBIDDEN'), f"actor {actor}: {r.stderr}"
        r = user_exec(db, 1, f"SELECT public.get_session_summary('{uid(99)}'::uuid);")
        assert expect_error(r, 'NOT_FOUND'), r.stderr
    T("Tổng kết: host/treasurer/finance staff thấy tiền từng người; cohost/người chơi không; member/ngoài/host CLB khác FORBIDDEN", t_summary_scopes)

    def t_summary_no_private_data():
        sid = create(1, 'Privacy')
        p = must_json(db, 5, f"SELECT public.request_join_session('{sid}'::uuid, '0912345678', '{newreq()}');", 'join contact')['player_id']
        start(sid)
        attend(sid, p)
        expense(sid, 90000)
        finalize(sid)
        complete(sid)
        for actor in (1, 5):
            text = must_user(db, actor, f"SELECT public.get_session_summary('{sid}'::uuid);", 'summary')
            text += must_user(db, actor, "SELECT public.list_session_history('history');", 'history')
            for needle in ('0912345678', 'contact', 'account_number', 'receiver', 'bank'):
                assert needle not in text, f"actor {actor} lộ '{needle}'"
    T("Tổng kết/lịch sử không trả contact, số tài khoản hoặc receiver snapshot", t_summary_no_private_data)

    def t_summary_matches_finance_and_rounding():
        sid = create(1, 'Rounding')
        players = [join(a, sid) for a in (5, 6, 7)]
        start(sid)
        for p in players:
            attend(sid, p)
        expense(sid, 100000)
        finalize(sid)
        complete(sid)
        must_user(db, 1, f"SELECT public.record_cash_payment('{players[0]}'::uuid, 20000, NULL, '{newreq()}');", 'cash')
        s = summary(sid, 1)['finance']
        fin = must_json(db, 1, f"SELECT public.get_session_finance('{sid}'::uuid, 1, 0);", 'finance')
        assert s['amount_due_total_vnd'] == 100000, s
        assert s['outstanding_total_vnd'] == fin['outstanding_total_vnd'] == 80000, (s, fin)
        assert sorted(x['amount_due_vnd'] for x in s['players']) == [33333, 33333, 33334], s['players']
    T("Tổng kết: chia 100k/3 không lệch đồng; outstanding khớp get_session_finance dù trang finance limit 1", t_summary_matches_finance_and_rounding)

    # ------------------------------------------------------------------ lịch sử
    def t_history_visibility():
        sid, _ = ready_session('HistVis')
        complete(sid)
        indep = create(1, 'HistIndep', club_link=False)
        must_user(db, 1, f"SELECT public.set_session_lifecycle('{indep}'::uuid, 'cancel', '{newreq()}');", 'cancel')

        def ids(actor, scope='history', **kw):
            return [x['id'] for x in history(actor, scope, limit=100, **kw)['items']]
        assert sid in ids(1) and indep in ids(1), 'host thấy cả buổi CLB và độc lập'
        assert sid not in ids(1, 'upcoming'), 'completed không nằm ở sắp tới'
        assert sid in ids(3) and indep not in ids(3), 'treasurer thấy buổi CLB, không thấy buổi độc lập'
        row5 = [x for x in history(5, limit=100)['items'] if x['id'] == sid]
        assert row5 and row5[0]['my_registration']['attendance_status'] == 'present', row5
        assert row5[0]['can_manage'] is False and row5[0]['can_view_finance'] is False
        assert sid not in ids(4), 'member không tham gia không thấy'
        assert ids(8) == [] and ids(8, 'upcoming') == [], 'người ngoài không thấy gì'
        assert sid not in ids(2), 'host CLB không quản lý buổi người khác'
        assert sid in ids(1, club_id=club) and indep not in ids(1, club_id=club), 'lọc CLB'
        draft = must_json(db, 1, f"SELECT public.create_session(p_venue_id=>'{S['venue']}'::uuid, p_title=>'Draft', p_starts_at=>'{iso(3)}', p_ends_at=>'{iso(3, 2)}', p_capacity=>4, p_court_count=>1, p_club_id=>NULL, p_visibility=>'unlisted', p_approval_mode=>'auto_confirm', p_fee_mode=>'split_actual', p_request_id=>'{newreq()}');", 'draft')['id']
        assert draft in ids(1, 'upcoming') and draft not in ids(5, 'upcoming')
    T("Lịch sử: host/treasurer/người chơi đúng phạm vi; member/ngoài/host CLB khác không thấy; lọc CLB; draft chỉ quản lý", t_history_visibility)

    def t_history_pagination():
        created = []
        for i in range(5):
            s = create(1, f'Page{i}', days=10 + i, club_link=False)
            must_user(db, 1, f"SELECT public.set_session_lifecycle('{s}'::uuid, 'cancel', '{newreq()}');", 'cancel')
            created.append(s)
        seen, cursor, pages = [], None, 0
        while True:
            page = history(1, limit=2, cursor=cursor)
            pages += 1
            assert len(page['items']) <= 2
            seen += page['items']
            cursor = page['next_cursor']
            if cursor is None:
                break
            assert pages < 50, 'cursor không dừng'
        ids = [x['id'] for x in seen]
        assert len(ids) == len(set(ids)), 'trang trùng lặp'
        assert all(c in ids for c in created), 'thiếu buổi khi phân trang'
        keys = [(x['starts_at'], x['id']) for x in seen]
        assert keys == sorted(keys, reverse=True), 'history phải giảm dần theo thời gian'
        up = history(1, 'upcoming', limit=100)['items']
        ukeys = [(x['starts_at'], x['id']) for x in up]
        assert ukeys == sorted(ukeys), 'upcoming tăng dần'
        assert history(1, limit=500)['limit'] == 100 and history(1, limit=0)['limit'] == 1
        assert history(8)['items'] == [] and history(8)['next_cursor'] is None, 'empty'
        for stmt in ["SELECT public.list_session_history('all');",
                     f"SELECT public.list_session_history('history', NULL, 20, now(), NULL);"]:
            r = user_exec(db, 1, stmt)
            assert expect_error(r, 'INVALID_INPUT'), r.stderr
    T("Lịch sử: cursor không trùng/thiếu, history giảm dần, upcoming tăng dần, kẹp limit, empty và input sai", t_history_pagination)

    def t_legacy_rows_listed():
        # Buổi demo cũ được migration chuyển đổi không làm hỏng RPC đọc mới.
        n = count("SELECT count(*) FROM public.sessions;")
        assert n > 0
        history(1, 'upcoming', limit=100)
        history(1, limit=100)
    if db == LEGACY:
        T("Nâng cấp: RPC lịch sử chạy trên DB có dữ liệu demo cũ", t_legacy_rows_listed)


run_suite(CLEAN)
run_suite(LEGACY)

passed = sum(1 for r in results if r['status'] == 'PASS')
failed = sum(1 for r in results if r['status'] == 'FAIL')
print("\n==========================================")
print(f"KẾT QUẢ KIỂM THỬ BH-07A: TỔNG {len(results)} | PASS {passed} | FAIL {failed}")
print("==========================================")

report_file = ROOT / f"bh07_test_results_{stamp}.json"
report_file.write_text(json.dumps({
    'timestamp': stamp,
    'tested_commit': subprocess.check_output(['git', '-C', str(REPO_ROOT), 'rev-parse', 'HEAD'], text=True).strip(),
    'worktree_dirty': bool(subprocess.check_output(['git', '-C', str(REPO_ROOT), 'status', '--porcelain'], text=True).strip()),
    'migration_sha256': {p.name: hashlib.sha256(p.read_bytes().replace(b'\r\n', b'\n')).hexdigest() for p in sorted((REPO_ROOT / 'supabase/migrations').glob('*.sql'))},
    'total': len(results),
    'passed': passed,
    'failed': failed,
    'tests': results,
}, indent=2, ensure_ascii=False), encoding='utf-8')
print(f"Results file: {report_file}")

if failed > 0:
    sys.exit(1)
