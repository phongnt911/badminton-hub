async page => {
  // Configuration constants (harness substitutes values in an ignored driver copy under .build/)
  const STEP = 'cohost_copy';
  const EXPECTED_RECEIVER = null;
  const EXPECTED_DOC_TIME_ORIGIN = null;

  const BASE_URL = 'http://127.0.0.1:8088';
  const SESSION_ID = '10000000-0000-4000-8000-000000000099';
  const SESSION_TITLE = 'UI Flow Session published to complete';
  const SESSION_URL = `${BASE_URL}/#/sessions/${SESSION_ID}`;
  const COHOST_EMAIL = 'cohosta@example.test';
  const GUEST_EMAIL = 'guesta@example.test';
  const PASSWORD = 'bh07-http-pass-123456';
  const VIETQR_ROUTE_PATTERN = 'https://img.vietqr.io/**';
  const QR_FALLBACK_TEXT = 'Không tải được ảnh QR. Dùng thông tin bên dưới để chuyển khoản.';
  const QR_MANUAL_NOTICE =
    'Mã QR chỉ là hướng dẫn chuyển khoản, KHÔNG tự xác nhận đã thu. Ban quản lý xác nhận thủ công sau khi nhận tiền.';

  // Validate step and injected constants before any browser interaction
  if (STEP !== 'cohost_copy' && STEP !== 'guest_copy_account' && STEP !== 'guest_copy_reference') {
    throw new Error('INVALID_DRIVER_STEP');
  }
  if (STEP === 'cohost_copy') {
    if (EXPECTED_RECEIVER !== null || EXPECTED_DOC_TIME_ORIGIN !== null) {
      throw new Error('INVALID_COHOST_DRIVER_CONFIG');
    }
  } else if (STEP === 'guest_copy_account') {
    if (!EXPECTED_RECEIVER || typeof EXPECTED_RECEIVER !== 'object' || Array.isArray(EXPECTED_RECEIVER)) {
      throw new Error('GUEST_RECEIVER_INVALID');
    }
    const receiverKeys = Object.keys(EXPECTED_RECEIVER).sort();
    const expectedKeys = ['account_name', 'account_number', 'bank_code', 'reference'];
    if (receiverKeys.length !== expectedKeys.length || receiverKeys.some((k, idx) => k !== expectedKeys[idx])) {
      throw new Error('GUEST_RECEIVER_KEYS_MISMATCH');
    }
    for (const key of expectedKeys) {
      const value = EXPECTED_RECEIVER[key];
      if (typeof value !== 'string' || value.trim().length === 0) {
        throw new Error('GUEST_RECEIVER_VALUE_INVALID');
      }
    }
    if (EXPECTED_DOC_TIME_ORIGIN !== null) {
      throw new Error('INVALID_GUEST_ACCOUNT_TIME_ORIGIN');
    }
  } else {
    // STEP === 'guest_copy_reference'
    if (EXPECTED_RECEIVER !== null) {
      throw new Error('INVALID_GUEST_REFERENCE_RECEIVER');
    }
    if (
      typeof EXPECTED_DOC_TIME_ORIGIN !== 'number' ||
      !Number.isFinite(EXPECTED_DOC_TIME_ORIGIN) ||
      EXPECTED_DOC_TIME_ORIGIN <= 0
    ) {
      throw new Error('INVALID_GUEST_REFERENCE_TIME_ORIGIN');
    }
  }

  // Guard loopback origin and initial page URL before attaching listeners or navigating
  const expectedBase = new URL(BASE_URL);
  if (expectedBase.origin !== 'http://127.0.0.1:8088') {
    throw new Error('INVALID_DRIVER_BASE_ORIGIN');
  }
  const initialUrl = page.url();
  if (STEP === 'guest_copy_reference') {
    if (initialUrl !== SESSION_URL) {
      return { ok: false, status: 'FAIL', error_code: 'UNEXPECTED_URL', step: STEP };
    }
    const initDocInfo = await page.evaluate(() => ({
      origin: (typeof window !== 'undefined' && window.location) ? String(window.location.origin) : '',
      timeOrigin: (typeof performance !== 'undefined') ? performance.timeOrigin : null,
    }));
    if (
      !initDocInfo ||
      initDocInfo.origin !== expectedBase.origin ||
      typeof initDocInfo.timeOrigin !== 'number' ||
      !Number.isFinite(initDocInfo.timeOrigin) ||
      initDocInfo.timeOrigin !== EXPECTED_DOC_TIME_ORIGIN
    ) {
      return { ok: false, status: 'FAIL', error_code: 'DOCUMENT_CHANGED', step: STEP };
    }
  } else if (initialUrl !== 'about:blank') {
    let initialOrigin = '';
    try {
      initialOrigin = new URL(initialUrl).origin;
    } catch (_) {
      throw new Error('INVALID_INITIAL_PAGE_URL');
    }
    if (initialOrigin !== expectedBase.origin) {
      throw new Error('UNEXPECTED_INITIAL_PAGE_ORIGIN');
    }
  }

  class Bh07DocumentChangedError extends Error {
    constructor() {
      super('DOCUMENT_CHANGED');
    }
  }

  class Bh07UnexpectedUrlError extends Error {
    constructor() {
      super('UNEXPECTED_URL');
    }
  }

  // Numeric console/pageerror counters only (never store raw messages, URLs, or secrets)
  const consoleSummary = {
    error_count: 0,
    warning_count: 0,
    pageerror_count: 0,
    offline_resource_errors: 0,
    qr_cors_errors: 0,
  };
  const onConsole = msg => {
    const type = msg.type();
    if (type === 'error') {
      consoleSummary.error_count++;
      const text = msg.text() || '';
      if (text.includes('ERR_INTERNET_DISCONNECTED')) {
        consoleSummary.offline_resource_errors++;
      } else if (text.includes('vietqr') || text.includes('CORS')) {
        consoleSummary.qr_cors_errors++;
      }
    } else if (type === 'warning') {
      consoleSummary.warning_count++;
    }
  };
  const onPageError = () => {
    consoleSummary.pageerror_count++;
  };
  page.on('console', onConsole);
  page.on('pageerror', onPageError);

  const VIETQR_GUARD_SYM = Symbol.for('bh07.vietqrGuard');
  const ctx = (typeof page.context === 'function') ? page.context() : null;

  function isVietqrRequest(req) {
    try {
      const urlStr = req && typeof req.url === 'function' ? req.url() : '';
      return new URL(urlStr).hostname.toLowerCase() === 'img.vietqr.io';
    } catch (_) {
      return false;
    }
  }

  async function ensureGuestContextVietqrGuard(mustAlreadyExist) {
    if (!ctx || typeof ctx.route !== 'function' || typeof ctx.on !== 'function') {
      throw new Error('VIETQR_CONTEXT_ROUTE_UNAVAILABLE');
    }
    const existing = ctx[VIETQR_GUARD_SYM];
    if (mustAlreadyExist) {
      if (
        !existing ||
        existing.installed !== true ||
        existing.scope !== 'context' ||
        existing.keptActive !== true ||
        !(existing.pendingReqs instanceof Set) ||
        typeof existing.fulfillFailedCount !== 'number'
      ) {
        throw new Error('VIETQR_CONTEXT_ROUTE_INACTIVE');
      }
      return existing;
    }
    if (existing && existing.installed === true) {
      return existing;
    }
    const guard = {
      installed: true,
      scope: 'context',
      pattern: VIETQR_ROUTE_PATTERN,
      routeFulfilledCount: 0,
      fulfillFailedCount: 0,
      seenCount: 0,
      escapedCount: 0,
      pendingReqs: new Set(),
      keptActive: true,
      fulfillStartedReqs: new WeakSet(),
    };
    ctx.on('request', req => {
      if (isVietqrRequest(req)) {
        guard.seenCount++;
        guard.pendingReqs.add(req);
      }
    });
    ctx.on('requestfinished', req => {
      if (isVietqrRequest(req) && !guard.fulfillStartedReqs.has(req)) {
        guard.pendingReqs.delete(req);
        guard.escapedCount++;
      }
    });
    ctx.on('requestfailed', req => {
      if (isVietqrRequest(req)) {
        if (!guard.fulfillStartedReqs.has(req)) guard.pendingReqs.delete(req);
        guard.escapedCount++;
      }
    });
    await ctx.route(VIETQR_ROUTE_PATTERN, async route => {
      const req = (route && typeof route.request === 'function') ? route.request() : null;
      if (req) {
        guard.fulfillStartedReqs.add(req);
        guard.pendingReqs.add(req);
      }
      try {
        // A local HTTP response avoids the CORS/network error from an aborted request.
        await route.fulfill({
          status: 404,
          headers: { 'access-control-allow-origin': expectedBase.origin },
          contentType: 'text/plain',
          body: '',
        });
        guard.routeFulfilledCount++;
      } catch (_) {
        guard.fulfillFailedCount++;
      } finally {
        if (req) {
          guard.pendingReqs.delete(req);
        }
      }
    });
    ctx[VIETQR_GUARD_SYM] = guard;
    return guard;
  }

  async function finalizeGuestVietqrBlock(guard, requireAtLeastOneFulfill) {
    for (let i = 0; i < 6 && guard.pendingReqs.size > 0; i++) {
      await page.waitForTimeout(25);
    }
    const pendingCount = guard.pendingReqs.size;
    if (guard.fulfillFailedCount > 0 || guard.escapedCount > 0) {
      throw new Error('VIETQR_ROUTE_FAILED');
    }
    if (pendingCount > 0 || guard.seenCount !== guard.routeFulfilledCount) {
      throw new Error('VIETQR_ROUTE_COUNTERS_INCOMPLETE');
    }
    if (requireAtLeastOneFulfill && guard.routeFulfilledCount < 1) {
      throw new Error('VIETQR_ROUTE_NOT_TRIGGERED');
    }
    return {
      route_scope: guard.scope,
      route_kept_active_after_step: guard.keptActive,
      route_fulfilled_count: guard.routeFulfilledCount,
      vietqr_seen_count: guard.seenCount,
      vietqr_escaped_count: guard.escapedCount,
      vietqr_pending_count: pendingCount,
      vietqr_fulfill_failed_count: guard.fulfillFailedCount,
    };
  }

  function escapeRegex(value) {
    return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  }

  function assertLoopbackOrigin() {
    let currentOrigin = '';
    try {
      currentOrigin = new URL(page.url()).origin;
    } catch (_) {
      throw new Error('INVALID_PAGE_URL_AFTER_NAVIGATION');
    }
    if (currentOrigin !== expectedBase.origin) {
      throw new Error('PAGE_LEFT_LOOPBACK_ORIGIN');
    }
  }

  async function getPositiveDocumentTimeOrigin() {
    const val = await page.evaluate(() => (typeof performance !== 'undefined' ? performance.timeOrigin : null));
    if (typeof val !== 'number' || !Number.isFinite(val) || val <= 0) {
      throw new Error('INVALID_DOCUMENT_TIME_ORIGIN');
    }
    return val;
  }

  async function assertGuestStep2Continuity() {
    if (page.url() !== SESSION_URL) {
      throw new Bh07UnexpectedUrlError();
    }
    const info = await page.evaluate(() => ({
      origin: (typeof window !== 'undefined' && window.location) ? String(window.location.origin) : '',
      timeOrigin: (typeof performance !== 'undefined') ? performance.timeOrigin : null,
    }));
    if (
      !info ||
      info.origin !== expectedBase.origin ||
      typeof info.timeOrigin !== 'number' ||
      !Number.isFinite(info.timeOrigin) ||
      info.timeOrigin !== EXPECTED_DOC_TIME_ORIGIN
    ) {
      throw new Bh07DocumentChangedError();
    }
    return info.timeOrigin;
  }

  async function enableAccessibility() {
    const placeholder = page
      .locator('flt-semantics-placeholder, [aria-label*="Enable accessibility"], button:has-text("Enable accessibility")')
      .first();
    const accountTab = page.getByRole('tab', { name: 'Tài Khoản' });
    const detailHeading = page.getByText('Chi tiết buổi chơi', { exact: true });
    const feeHeading = page.getByText('Phần phí của bạn', { exact: true });
    await Promise.race([
      placeholder.waitFor({ state: 'attached', timeout: 15000 }).catch(() => {}),
      accountTab.waitFor({ state: 'visible', timeout: 15000 }).catch(() => {}),
      detailHeading.waitFor({ state: 'visible', timeout: 15000 }).catch(() => {}),
      feeHeading.waitFor({ state: 'visible', timeout: 15000 }).catch(() => {}),
    ]);
    try {
      if (await placeholder.count() > 0) {
        await placeholder.evaluate(el => el.click());
      }
    } catch (_) {
      // Placeholder may already be activated or detached
    }
    await page.waitForTimeout(400);
  }

  async function waitForSnapshot(predicate, errorCode, timeoutMs = 15000, pollIntervalMs = 400) {
    const start = Date.now();
    while (Date.now() - start < timeoutMs) {
      const snap = await page.locator('body').ariaSnapshot();
      if (await predicate(snap)) {
        return snap;
      }
      await page.waitForTimeout(pollIntervalMs);
    }
    throw new Error(errorCode);
  }

  async function settleInput() {
    const committed = await page.evaluate(() => Promise.race([
      new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true)))),
      new Promise(resolve => setTimeout(() => resolve(false), 5000)),
    ]));
    if (!committed) throw new Error('LOGIN_INPUT_FRAME_TIMEOUT');
  }

  async function enterInput(field, value) {
    await field.waitFor({ state: 'visible', timeout: 10000 });
    for (let attempt = 0; attempt < 2; attempt++) {
      await field.click();
      await settleInput();
      await field.press('ControlOrMeta+a');
      await field.press('Backspace');
      await field.pressSequentially(value, { delay: 15 });
      await settleInput();
      if (await field.inputValue() === value) return;
    }
    throw new Error('LOGIN_INPUT_VALUE_NOT_RETAINED');
  }

  async function bootstrapFreshGuestAndLogin(email, expectedIdentity) {
    await page.goto(`${BASE_URL}/#/`);
    assertLoopbackOrigin();

    // Repeatedly activate semantics until root Account tab is visible (bounded 20s deadline)
    const accountTab = page.getByRole('tab', { name: 'Tài Khoản' });
    const bootstrapDeadline = Date.now() + 20000;
    while (!(await accountTab.isVisible().catch(() => false))) {
      await enableAccessibility();
      if (await accountTab.isVisible().catch(() => false)) {
        break;
      }
      if (Date.now() >= bootstrapDeadline) {
        throw new Error('ACCOUNT_TAB_NOT_VISIBLE');
      }
      await page.waitForTimeout(400);
    }
    await accountTab.waitFor({ state: 'visible', timeout: 10000 });
    await accountTab.click();

    await waitForSnapshot(
      snap => snap.includes('Bạn đang xem dưới dạng khách') && snap.includes('Đăng Nhập / Đăng Ký'),
      'FRESH_GUEST_STATE_MISSING'
    );

    const loginCta = page.getByRole('button', { name: 'Đăng Nhập / Đăng Ký' });
    await loginCta.waitFor({ state: 'visible', timeout: 10000 });
    await loginCta.click();

    const emailField = page.getByRole('textbox', { name: 'Email' });
    const passField = page.getByRole('textbox', { name: 'Mật khẩu' });
    await enterInput(emailField, email);
    await enterInput(passField, PASSWORD);
    await passField.press('Tab');
    await settleInput();
    if (await emailField.inputValue() !== email || await passField.inputValue() !== PASSWORD) {
      throw new Error('LOGIN_FORM_VALUES_NOT_RETAINED');
    }

    const submitBtn = page.getByRole('button', { name: 'Đăng Nhập', exact: true });
    await submitBtn.waitFor({ state: 'visible', timeout: 10000 });
    await submitBtn.click();

    await waitForSnapshot(
      snap => snap.includes(expectedIdentity) && snap.includes('Đã xác thực'),
      'AUTHENTICATED_ACTOR_STATE_MISSING'
    );
  }

  try {
    if (STEP === 'cohost_copy') {
      await bootstrapFreshGuestAndLogin(COHOST_EMAIL, COHOST_EMAIL);

      await page.goto(SESSION_URL);
      assertLoopbackOrigin();
      await enableAccessibility();

      await waitForSnapshot(
        snap => snap.includes(SESSION_TITLE) && snap.includes('Tổng kết buổi'),
        'COHOST_SESSION_DETAIL_MISSING'
      );

      const summaryBtn = page.getByRole('button', { name: /^Tổng kết buổi/ });
      await summaryBtn.waitFor({ state: 'visible', timeout: 10000 });
      await summaryBtn.click();

      const summarySnap = await waitForSnapshot(
        snap =>
          snap.includes('Tổng kết buổi') &&
          snap.includes(SESSION_TITLE) &&
          snap.includes('Chỉ xem số lượng'),
        'COHOST_SUMMARY_MISSING'
      );

      const hasPresent = /(?:Có mặt|Có mặt:)\s+2(?!\d)/.test(summarySnap);
      const hasAbsent = /(?:Vắng|Vắng:)\s+0(?!\d)/.test(summarySnap);
      const hasConfirmed = /(?:Đã xác nhận|Đã xác nhận:)\s+2(?!\d)/.test(summarySnap);
      if (!hasPresent || !hasAbsent || !hasConfirmed) {
        throw new Error('COHOST_SUMMARY_COUNTS_MISMATCH');
      }

      const forbiddenUiTokens = [
        'Tài chính tổng hợp',
        'Tổng chi phí',
        'Tổng phải thu',
        'Đã thu',
        'Còn phải thu',
        '200,000',
        '100,000',
        '200000',
        '100000',
        'VNĐ',
        'VND',
      ];
      if (forbiddenUiTokens.some(token => summarySnap.includes(token))) {
        throw new Error('COHOST_SUMMARY_FORBIDDEN_FINANCE');
      }

      const docOriginBeforeCopy = await getPositiveDocumentTimeOrigin();
      const copySummaryBtn = page.getByRole('button', { name: 'Sao chép tổng kết', exact: true });
      await copySummaryBtn.waitFor({ state: 'visible', timeout: 10000 });
      await copySummaryBtn.scrollIntoViewIfNeeded();
      await copySummaryBtn.click();

      await waitForSnapshot(
        snap => snap.includes('Đã sao chép tổng kết buổi.'),
        'COHOST_COPY_SNACKBAR_MISSING'
      );

      assertLoopbackOrigin();
      const docOriginAfterCopy = await getPositiveDocumentTimeOrigin();
      if (docOriginAfterCopy !== docOriginBeforeCopy) {
        throw new Error('COHOST_COPY_DOCUMENT_CHANGED');
      }

      return {
        ok: true,
        step: STEP,
        document_time_origin: docOriginAfterCopy,
        copy_clicked: true,
        url_origin: expectedBase.origin,
        session_id: SESSION_ID,
        ui_count_only: true,
        recorded_console_summary: consoleSummary,
      };
    }

    if (STEP === 'guest_copy_account') {
      // Install context-level persistent VietQR block BEFORE any navigation; kept active until browser close
      const guestGuard = await ensureGuestContextVietqrGuard(false);

      await bootstrapFreshGuestAndLogin(GUEST_EMAIL, GUEST_EMAIL);

      await page.goto(SESSION_URL);
      assertLoopbackOrigin();
      await enableAccessibility();

      const guestDetailSnap = await waitForSnapshot(
        snap => snap.includes(SESSION_TITLE) && snap.includes('Phần phí của tôi'),
        'GUEST_SESSION_DETAIL_MISSING'
      );

      if (
        guestDetailSnap.includes('Tổng kết buổi') ||
        guestDetailSnap.includes('Tài chính & thu tiền') ||
        guestDetailSnap.includes('Tài chính tổng hợp')
      ) {
        throw new Error('GUEST_DETAIL_FORBIDDEN_MANAGEMENT');
      }

      const ownFeeBtn = page.getByRole('button', { name: /^Phần phí của tôi/ });
      await ownFeeBtn.waitFor({ state: 'visible', timeout: 10000 });
      await ownFeeBtn.click();

      const feeQrSnap = await waitForSnapshot(
        snap =>
          snap.includes('Phần phí của bạn') &&
          snap.includes('Chuyển khoản để thanh toán') &&
          snap.includes(QR_FALLBACK_TEXT) &&
          snap.includes(QR_MANUAL_NOTICE),
        'GUEST_QR_FALLBACK_OR_FEE_UI_MISSING'
      );

      if (feeQrSnap.includes('Tài chính tổng hợp') || feeQrSnap.includes('Tổng kết buổi')) {
        throw new Error('GUEST_FEE_FORBIDDEN_FINANCE');
      }

      const hasDue = /Phải trả:?\s*100,000\s*VNĐ(?!\d)/.test(feeQrSnap);
      const hasPaid = /Đã trả:?\s*0\s*VNĐ(?!\d)/.test(feeQrSnap);
      const hasOutstanding = /Còn lại:?\s*100,000\s*VNĐ(?!\d)/.test(feeQrSnap);
      if (!hasDue || !hasPaid || !hasOutstanding) {
        throw new Error('GUEST_FEE_AMOUNTS_MISMATCH');
      }

      const bankRe = new RegExp(`Ngân hàng\\s+${escapeRegex(EXPECTED_RECEIVER.bank_code)}\\s+Số tài khoản`);
      const acctRe = new RegExp(`Số tài khoản\\s+${escapeRegex(EXPECTED_RECEIVER.account_number)}\\s+Chủ tài khoản`);
      const nameRe = new RegExp(`Chủ tài khoản\\s+${escapeRegex(EXPECTED_RECEIVER.account_name)}\\s+Số tiền`);
      const amountRe = /Số tiền\s+100,000\s+VNĐ\s+Nội dung/;
      const refRe = new RegExp(`Nội dung\\s+${escapeRegex(EXPECTED_RECEIVER.reference)}\\s+Mã QR chỉ là hướng dẫn`);
      if (
        !bankRe.test(feeQrSnap) ||
        !acctRe.test(feeQrSnap) ||
        !nameRe.test(feeQrSnap) ||
        !amountRe.test(feeQrSnap) ||
        !refRe.test(feeQrSnap)
      ) {
        throw new Error('GUEST_RECEIVER_DETAILS_MISMATCH');
      }

      // Verify submit CTA exists without clicking it (read-only test)
      const submitPaymentBtn = page.getByRole('button', { name: 'Tôi đã chuyển khoản', exact: true });
      await submitPaymentBtn.waitFor({ state: 'visible', timeout: 5000 });

      const docOriginBeforeCopy = await getPositiveDocumentTimeOrigin();
      const copyAcctBtn = page.getByRole('button', { name: 'Sao chép Số tài khoản', exact: true });
      await copyAcctBtn.waitFor({ state: 'visible', timeout: 10000 });
      await copyAcctBtn.scrollIntoViewIfNeeded();
      await copyAcctBtn.click();

      await waitForSnapshot(
        snap => snap.includes('Đã sao chép Số tài khoản'),
        'GUEST_ACCOUNT_COPY_SNACKBAR_MISSING'
      );

      if (page.url() !== SESSION_URL) {
        throw new Error('GUEST_ACCOUNT_COPY_URL_CHANGED');
      }
      const docOriginAfterCopy = await getPositiveDocumentTimeOrigin();
      if (docOriginAfterCopy !== docOriginBeforeCopy) {
        throw new Error('GUEST_ACCOUNT_COPY_DOCUMENT_CHANGED');
      }

      const step1VietqrBlock = await finalizeGuestVietqrBlock(guestGuard, true);

      return {
        ok: true,
        step: STEP,
        document_time_origin: docOriginAfterCopy,
        copy_clicked: true,
        url_origin: expectedBase.origin,
        session_id: SESSION_ID,
        qr_fallback_verified: true,
        expected_info_matched: true,
        manual_notice_verified: true,
        payment_not_submitted: true,
        fulfilled_count: step1VietqrBlock.route_fulfilled_count,
        vietqr_block: step1VietqrBlock,
        recorded_console_summary: consoleSummary,
      };
    }

    // Keep the fee document through the second copy and verify the context route is still active.
    const guestStep2Guard = await ensureGuestContextVietqrGuard(true);
    if (guestStep2Guard.escapedCount > 0) {
      throw new Error('VIETQR_ESCAPED_BEFORE_GUEST_REFERENCE');
    }

    await assertGuestStep2Continuity();
    await enableAccessibility();
    await assertGuestStep2Continuity();

    const step2FeeSnap = await waitForSnapshot(
      snap =>
        snap.includes('Phần phí của bạn') &&
        snap.includes('Chuyển khoản để thanh toán') &&
        snap.includes(QR_FALLBACK_TEXT) &&
        snap.includes(QR_MANUAL_NOTICE),
      'GUEST_REF_QR_FALLBACK_OR_FEE_UI_MISSING'
    );
    if (step2FeeSnap.includes('Tài chính tổng hợp') || step2FeeSnap.includes('Tổng kết buổi')) {
      throw new Error('GUEST_FEE_FORBIDDEN_FINANCE');
    }

    const submitPaymentBtn2 = page.getByRole('button', { name: 'Tôi đã chuyển khoản', exact: true });
    await submitPaymentBtn2.waitFor({ state: 'visible', timeout: 5000 });

    const copyRefBtn = page.getByRole('button', { name: 'Sao chép Nội dung', exact: true });
    try {
      await copyRefBtn.waitFor({ state: 'visible', timeout: 10000 });
    } catch (err) {
      if (err?.name === 'TimeoutError') throw new Error('GUEST_REF_COPY_BUTTON_NOT_VISIBLE');
      throw err;
    }
    await copyRefBtn.scrollIntoViewIfNeeded();
    await assertGuestStep2Continuity();
    await copyRefBtn.click();
    await assertGuestStep2Continuity();

    await waitForSnapshot(
      snap => snap.includes('Đã sao chép Nội dung'),
      'GUEST_REF_COPY_SNACKBAR_MISSING'
    );

    const docOriginFinal = await assertGuestStep2Continuity();
    // Retire the fee document before collecting the final counters. The route stays active through CLI close.
    await page.goto('about:blank', { waitUntil: 'load', timeout: 10000 });
    if (page.url() !== 'about:blank') throw new Error('GUEST_FEE_DOCUMENT_NOT_RETIRED');
    const step2VietqrBlock = await finalizeGuestVietqrBlock(guestStep2Guard, false);
    return {
      ok: true,
      step: STEP,
      document_time_origin: docOriginFinal,
      copy_clicked: true,
      url_origin: expectedBase.origin,
      session_id: SESSION_ID,
      payment_not_submitted: true,
      fulfilled_count: step2VietqrBlock.route_fulfilled_count,
      vietqr_block: step2VietqrBlock,
      recorded_console_summary: consoleSummary,
    };
  } catch (err) {
    if (err instanceof Bh07DocumentChangedError) {
      return { ok: false, status: 'FAIL', error_code: 'DOCUMENT_CHANGED', step: STEP };
    }
    if (err instanceof Bh07UnexpectedUrlError) {
      return { ok: false, status: 'FAIL', error_code: 'UNEXPECTED_URL', step: STEP };
    }
    throw err;
  } finally {
    // Persistent VietQR context route is intentionally retained until browser/session closes
    try {
      page.off('console', onConsole);
      page.off('pageerror', onPageError);
    } catch (_) {
      throw new Error('DRIVER_LISTENER_CLEANUP_FAILED');
    }
  }
}
