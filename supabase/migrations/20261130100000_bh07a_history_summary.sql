-- BH-07A: lịch sử buổi và tổng kết sau complete (chỉ RPC đọc, không đổi bảng).
-- Forward migration; không sửa migration BH-02..06 đã chia sẻ.
--
-- Khoảng trống được bổ sung:
--   1. list_my_sessions (BH-04) chỉ trả buổi actor quản lý/tài chính, sắp xếp tăng dần
--      với offset, không có tab lịch sử và không gồm người chơi đã tham gia.
--      => list_session_history: tách upcoming/history, cursor (starts_at, id) ổn định,
--         lọc CLB, gồm buổi actor có đăng ký.
--   2. Chưa có nguồn tổng kết server-side; client không được tự cộng từ trang bị cắt.
--      => get_session_summary: số người, chi phí, phải thu/đã thu/còn nợ do DB tính,
--         chi tiết tiền theo người chỉ cho quyền tài chính; người chơi chỉ thấy phần mình.
-- Không có mutation mới: complete_session và các RPC thanh toán giữ nguyên contract BH-06.

-- ============================================================================
-- 1. list_session_history — danh sách buổi của tôi theo tab, phân trang cursor
-- ============================================================================
CREATE OR REPLACE FUNCTION public.list_session_history(
  p_scope TEXT DEFAULT 'history',
  p_club_id UUID DEFAULT NULL,
  p_limit INT DEFAULT 20,
  p_cursor_starts_at TIMESTAMPTZ DEFAULT NULL,
  p_cursor_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID := auth.uid();
  v_limit INT;
  v_items JSONB;
  v_count INT;
  v_last JSONB;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED: Cần đăng nhập để xem lịch sử buổi' USING ERRCODE = '42501';
  END IF;
  IF p_scope IS NULL OR p_scope NOT IN ('upcoming', 'history') THEN
    RAISE EXCEPTION 'INVALID_INPUT: scope phải là upcoming hoặc history' USING ERRCODE = '22023';
  END IF;
  IF (p_cursor_starts_at IS NULL) <> (p_cursor_id IS NULL) THEN
    RAISE EXCEPTION 'INVALID_INPUT: cursor cần đủ starts_at và id' USING ERRCODE = '22023';
  END IF;

  -- Mặc định 20, tối đa 100 (docs/08 §5).
  v_limit := LEAST(GREATEST(COALESCE(p_limit, 20), 1), 100);

  -- Lấy limit + 1 dòng để biết còn trang sau mà không cần đếm toàn bộ lịch sử.
  WITH visible AS (
    SELECT s.id, s.club_id, s.title, s.starts_at, s.ends_at, s.capacity, s.court_count,
           s.visibility, s.lifecycle, s.fee_mode, s.member_fee_vnd, s.guest_fee_vnd,
           s.version, s.venue_id, s.host_user_id,
           -- Quyền tính lại theo từng buổi; ẩn nút ở UI chỉ là trải nghiệm.
           public.has_session_management_access(s.id, v_actor) AS can_manage,
           public.has_session_finance_access(s.id, v_actor) AS can_view_finance,
           sp.id AS my_player_id, sp.registration_status AS my_registration_status,
           sp.attendance_status AS my_attendance_status
    FROM public.sessions s
    LEFT JOIN public.session_players sp ON sp.session_id = s.id AND sp.user_id = v_actor
    WHERE (p_club_id IS NULL OR s.club_id = p_club_id)
      AND (
        (p_scope = 'upcoming' AND s.lifecycle IN ('draft', 'published', 'in_progress'))
        OR (p_scope = 'history' AND s.lifecycle IN ('completed', 'cancelled'))
      )
      AND (
        p_cursor_starts_at IS NULL
        OR (p_scope = 'upcoming' AND (s.starts_at, s.id) > (p_cursor_starts_at, p_cursor_id))
        OR (p_scope = 'history' AND (s.starts_at, s.id) < (p_cursor_starts_at, p_cursor_id))
      )
  ), page AS (
    SELECT v.* FROM visible v
    -- Người tham gia chỉ thấy buổi mình có đăng ký; draft chỉ dành cho người quản lý.
    WHERE v.can_manage OR v.can_view_finance
       OR (v.my_player_id IS NOT NULL AND v.lifecycle <> 'draft')
    ORDER BY
      CASE WHEN p_scope = 'upcoming' THEN v.starts_at END ASC,
      CASE WHEN p_scope = 'upcoming' THEN v.id END ASC,
      CASE WHEN p_scope = 'history' THEN v.starts_at END DESC,
      CASE WHEN p_scope = 'history' THEN v.id END DESC
    LIMIT v_limit + 1
  ), numbered AS (
    SELECT p.*, row_number() OVER (
      ORDER BY
        CASE WHEN p_scope = 'upcoming' THEN p.starts_at END ASC,
        CASE WHEN p_scope = 'upcoming' THEN p.id END ASC,
        CASE WHEN p_scope = 'history' THEN p.starts_at END DESC,
        CASE WHEN p_scope = 'history' THEN p.id END DESC
    ) AS rn
    FROM page p
  )
  SELECT
    COALESCE(jsonb_agg(jsonb_build_object(
      'id', n.id,
      'club_id', n.club_id,
      'club_name', c.name,
      'title', n.title,
      'starts_at', n.starts_at,
      'ends_at', n.ends_at,
      'capacity', n.capacity,
      'court_count', n.court_count,
      'visibility', n.visibility,
      'lifecycle', n.lifecycle,
      'fee_mode', n.fee_mode,
      'member_fee_vnd', n.member_fee_vnd,
      'guest_fee_vnd', n.guest_fee_vnd,
      'venue_name', v.name,
      'venue_area', v.area,
      'host_display_name', pr.display_name,
      'confirmed_count', (
        SELECT count(*)::int FROM public.session_players x
        WHERE x.session_id = n.id AND x.registration_status = 'confirmed'
      ),
      'version', n.version,
      'is_host', n.host_user_id = v_actor,
      'can_manage', n.can_manage,
      'can_view_finance', n.can_view_finance,
      'my_registration', CASE WHEN n.my_player_id IS NULL THEN NULL ELSE jsonb_build_object(
        'player_id', n.my_player_id,
        'registration_status', n.my_registration_status,
        'attendance_status', n.my_attendance_status) END
    ) ORDER BY n.rn) FILTER (WHERE n.rn <= v_limit), '[]'::jsonb),
    count(*)::int
  INTO v_items, v_count
  FROM numbered n
  LEFT JOIN public.clubs c ON c.id = n.club_id
  LEFT JOIN public.venues v ON v.id = n.venue_id
  LEFT JOIN public.profiles pr ON pr.id = n.host_user_id;

  IF v_count > v_limit THEN
    v_last := v_items -> (v_limit - 1);
  END IF;

  RETURN jsonb_build_object(
    'scope', p_scope,
    'items', v_items,
    'limit', v_limit,
    'next_cursor', CASE WHEN v_last IS NULL THEN NULL ELSE jsonb_build_object(
      'starts_at', v_last -> 'starts_at', 'id', v_last -> 'id') END
  );
END;
$$;
REVOKE ALL ON FUNCTION public.list_session_history(TEXT, UUID, INT, TIMESTAMPTZ, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_session_history(TEXT, UUID, INT, TIMESTAMPTZ, UUID) TO authenticated;

-- ============================================================================
-- 2. get_session_summary — tổng kết buổi theo quyền (mọi số tiền do DB tính)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.get_session_summary(p_session_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_actor UUID := auth.uid();
  v_session RECORD;
  v_can_manage BOOLEAN;
  v_can_finance BOOLEAN;
  v_my_player RECORD;
  v_rev UUID;
  v_finance JSONB := NULL;
  v_mine JSONB := NULL;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'UNAUTHENTICATED: Cần đăng nhập để xem tổng kết buổi' USING ERRCODE = '42501';
  END IF;

  SELECT s.id, s.club_id, s.title, s.starts_at, s.ends_at, s.lifecycle, s.fee_mode,
         s.version, s.billing_input_version, c.name AS club_name,
         v.name AS venue_name, v.area AS venue_area, pr.display_name AS host_display_name
  INTO v_session
  FROM public.sessions s
  LEFT JOIN public.clubs c ON c.id = s.club_id
  LEFT JOIN public.venues v ON v.id = s.venue_id
  LEFT JOIN public.profiles pr ON pr.id = s.host_user_id
  WHERE s.id = p_session_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOT_FOUND: Buổi chơi không tồn tại' USING ERRCODE = 'P0002';
  END IF;

  v_can_manage := public.has_session_management_access(p_session_id, v_actor);
  v_can_finance := public.has_session_finance_access(p_session_id, v_actor);
  SELECT sp.id, sp.registration_status, sp.attendance_status
  INTO v_my_player
  FROM public.session_players sp
  WHERE sp.session_id = p_session_id AND sp.user_id = v_actor;

  -- Tổng kết không phải dữ liệu công khai: chỉ quản lý/tài chính hoặc người có đăng ký
  -- (không tính draft). Thành viên CLB không tham gia buổi không đọc được.
  IF NOT (v_can_manage OR v_can_finance
          OR (v_my_player.id IS NOT NULL AND v_session.lifecycle <> 'draft')) THEN
    RAISE EXCEPTION 'FORBIDDEN: Không có quyền xem tổng kết buổi này' USING ERRCODE = '42501';
  END IF;

  v_rev := public.active_charge_revision_id(p_session_id);

  -- Tiền theo người: chỉ người có quyền tài chính. Danh sách đầy đủ (capacity ≤ 200)
  -- để tổng không bị tính từ trang cắt; không trả contact/bank.
  IF v_can_finance THEN
    WITH players AS (
      SELECT sp.id, sp.display_name, sp.participant_type, sp.registration_status,
             sp.attendance_status, sp.fee_exempt,
             COALESCE((SELECT SUM(sc.amount_due_vnd) FROM public.session_charges sc
                       WHERE sc.revision_id = v_rev AND sc.session_player_id = sp.id), 0) AS due,
             COALESCE((SELECT SUM(p.amount_vnd) FROM public.payments p
                       WHERE p.session_player_id = sp.id AND p.status = 'confirmed'), 0) AS paid,
             COALESCE((SELECT SUM(p.amount_vnd) FROM public.payments p
                       WHERE p.session_player_id = sp.id AND p.status = 'submitted'), 0) AS pending
      FROM public.session_players sp
      WHERE sp.session_id = p_session_id
    ), relevant AS (
      -- Người confirmed, hoặc người đã bị loại nhưng còn khoản phải thu/đã trả/chờ xác nhận.
      SELECT * FROM players
      WHERE registration_status = 'confirmed' OR due > 0 OR paid > 0 OR pending > 0
    )
    SELECT jsonb_build_object(
      'billing_state', public.session_billing_state(p_session_id),
      'billing_input_version', v_session.billing_input_version,
      'active_revision', CASE WHEN v_rev IS NULL THEN NULL ELSE (
        SELECT jsonb_build_object(
          'revision_id', cr.id, 'revision_no', cr.revision_no,
          'source_version', cr.source_version, 'fee_mode', cr.fee_mode,
          'allocation_total_vnd', cr.allocation_total_vnd, 'finalized_at', cr.finalized_at)
        FROM public.charge_revisions cr WHERE cr.id = v_rev) END,
      'expenses_total_vnd', (
        SELECT COALESCE(SUM(amount_vnd), 0) FROM public.session_expenses
        WHERE session_id = p_session_id AND status = 'posted'),
      'amount_due_total_vnd', (SELECT COALESCE(SUM(due), 0) FROM relevant),
      'total_paid_vnd', (SELECT COALESCE(SUM(paid), 0) FROM relevant),
      'pending_submitted_vnd', (SELECT COALESCE(SUM(pending), 0) FROM relevant),
      'outstanding_total_vnd', (SELECT COALESCE(SUM(GREATEST(0, due - paid)), 0) FROM relevant),
      'unpaid_player_count', (SELECT count(*)::int FROM relevant WHERE due > paid),
      'players', (
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
          'player_id', r.id,
          'display_name', r.display_name,
          'participant_type', r.participant_type,
          'registration_status', r.registration_status,
          'attendance_status', r.attendance_status,
          'fee_exempt', r.fee_exempt,
          'amount_due_vnd', r.due,
          'total_paid_vnd', r.paid,
          'pending_submitted_vnd', r.pending,
          'outstanding_vnd', GREATEST(0, r.due - r.paid)
        ) ORDER BY r.display_name, r.id), '[]'::jsonb)
        FROM relevant r)
    ) INTO v_finance;
  END IF;

  -- Phần của chính người xem (kể cả khi người đó cũng là host).
  IF v_my_player.id IS NOT NULL THEN
    v_mine := jsonb_build_object(
      'player_id', v_my_player.id,
      'registration_status', v_my_player.registration_status,
      'attendance_status', v_my_player.attendance_status
    ) || (public.player_charge_snapshot(v_my_player.id)
          - 'session_id' - 'player_id' - 'active_revision_id' - 'source_version');
  END IF;

  RETURN jsonb_build_object(
    'session_id', v_session.id,
    'club_id', v_session.club_id,
    'club_name', v_session.club_name,
    'title', v_session.title,
    'starts_at', v_session.starts_at,
    'ends_at', v_session.ends_at,
    'lifecycle', v_session.lifecycle,
    'fee_mode', v_session.fee_mode,
    'venue_name', v_session.venue_name,
    'venue_area', v_session.venue_area,
    'host_display_name', v_session.host_display_name,
    'session_version', v_session.version,
    'can_manage', v_can_manage,
    'can_view_finance', v_can_finance,
    'attendance', (
      SELECT jsonb_build_object(
        'confirmed_count', count(*) FILTER (WHERE registration_status = 'confirmed')::int,
        'present_count', count(*) FILTER (WHERE attendance_status = 'present')::int,
        'no_show_count', count(*) FILTER (WHERE attendance_status = 'no_show')::int,
        'not_checked_in_count', count(*) FILTER (
          WHERE registration_status = 'confirmed' AND attendance_status = 'not_checked_in')::int)
      FROM public.session_players WHERE session_id = p_session_id),
    'finance', v_finance,
    'my_registration', v_mine
  );
END;
$$;
REVOKE ALL ON FUNCTION public.get_session_summary(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_session_summary(UUID) TO authenticated;
