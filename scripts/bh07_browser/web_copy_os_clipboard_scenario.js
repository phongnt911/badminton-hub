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
    throw new Error('Guard failed: STEP must be cohost_copy, guest_copy_account, or guest_copy_reference');
  }
  if (STEP === 'cohost_copy') {
    if (EXPECTED_RECEIVER !== null || EXPECTED_DOC_TIME_ORIGIN !== null) {
      throw new Error('Guard failed: cohost_copy must have null EXPECTED_RECEIVER and EXPECTED_DOC_TIME_ORIGIN');
    }
  } else if (STEP === 'guest_copy_account') {
    if (!EXPECTED_RECEIVER || typeof EXPECTED_RECEIVER !== 'object' || Array.isArray(EXPECTED_RECEIVER)) {
      throw new Error('Guard failed: EXPECTED_RECEIVER must be a non-null plain object in guest_copy_account');
    }
    const receiverKeys = Object.keys(EXPECTED_RECEIVER).sort();
    const expectedKeys = ['account_name', 'account_number', 'bank_code', 'reference'];
    if (receiverKeys.length !== expectedKeys.length || receiverKeys.some((k, idx) => k !== expectedKeys[idx])) {
      throw new Error('Guard failed: EXPECTED_RECEIVER keys mismatch');
    }
    for (const key of expectedKeys) {
      const value = EXPECTED_RECEIVER[key];
      if (typeof value !== 'string' || value.trim().length === 0) {
        throw new Error(`Guard failed: EXPECTED_RECEIVER.${key} must be a non-empty string`);
      }
    }
    if (EXPECTED_DOC_TIME_ORIGIN !== null) {
      throw new Error('Guard failed: guest_copy_account must have null EXPECTED_DOC_TIME_ORIGIN');
    }
  } else {
    // STEP === 'guest_copy_reference'
    if (EXPECTED_RECEIVER !== null) {
      throw new Error('Guard failed: guest_copy_reference must have null EXPECTED_RECEIVER');
    }
    if (
      typeof EXPECTED_DOC_TIME_ORIGIN !== 'number' ||
      !Number.isFinite(EXPECTED_DOC_TIME_ORIGIN) ||
      EXPECTED_DOC_TIME_ORIGIN <= 0
    ) {
      throw new Error('Guard failed: EXPECTED_DOC_TIME_ORIGIN must be a positive finite number in guest_copy_reference');
    }
  }

  // Guard loopback origin and initial page URL before attaching listeners or navigating
  const expectedBase = new URL(BASE_URL);
  if (expectedBase.origin !== 'http://127.0.0.1:8088') {
    throw new Error('Guard failed: BASE_URL origin must be exactly http://127.0.0.1:8088');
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
      throw new Error('Guard failed: invalid initial page URL');
    }
    if (initialOrigin !== expectedBase.origin) {
      throw new Error('Guard failed: initial page origin does not match http://127.0.0.1:8088');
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
      throw new Error('Guard failed: Playwright BrowserContext with route and listeners is required');
    }
    const existing = ctx[VIETQR_GUARD_SYM];
    if (mustAlreadyExist) {
      if (
        !existing ||
        existing.installed !== true ||
        existing.scope !== 'context' ||
        existing.keptActive !== true ||
        !(existing.pendingReqs instanceof Set) ||
        typeof existing.abortFailedCount !== 'number'
      ) {
        throw new Error('Guard failed: persistent VietQR context route is not active');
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
      routeAbortCount: 0,
      abortFailedCount: 0,
      seenCount: 0,
      escapedCount: 0,
      pendingReqs: new Set(),
      keptActive: true,
      abortedReqs: new WeakSet(),
    };
    ctx.on('request', req => {
      if (isVietqrRequest(req)) {
        guard.seenCount++;
        guard.pendingReqs.add(req);
      }
    });
    ctx.on('requestfinished', req => {
      if (isVietqrRequest(req)) {
        guard.pendingReqs.delete(req);
        if (!guard.abortedReqs.has(req)) {
          guard.escapedCount++;
        }
      }
    });
    ctx.on('requestfailed', req => {
      if (isVietqrRequest(req)) {
        guard.pendingReqs.delete(req);
        if (!guard.abortedReqs.has(req)) {
          guard.escapedCount++;
        }
      }
    });
    await ctx.route(VIETQR_ROUTE_PATTERN, async route => {
      const req = (route && typeof route.request === 'function') ? route.request() : null;
      if (req) {
        guard.pendingReqs.add(req);
      }
      try {
        await route.abort();
        if (req) {
          guard.abortedReqs.add(req);
          guard.pendingReqs.delete(req);
        }
        guard.routeAbortCount++;
      } catch (_) {
        guard.abortFailedCount++;
        if (req) {
          guard.pendingReqs.delete(req);
        }
        guard.escapedCount++;
      }
    });
    ctx[VIETQR_GUARD_SYM] = guard;
    return guard;
  }

  async function finalizeGuestVietqrBlock(guard, requireAtLeastOneAbort) {
    for (let i = 0; i < 6 && guard.pendingReqs.size > 0; i++) {
      await page.waitForTimeout(25);
    }
    const pendingCount = guard.pendingReqs.size;
    if (guard.abortFailedCount > 0 || guard.escapedCount > 0) {
      throw new Error('VietQR request escaped or route abort failed');
    }
    if (pendingCount > 0 || guard.seenCount !== guard.routeAbortCount) {
      throw new Error('VietQR request counters incomplete (seen/abort/pending mismatch)');
    }
    if (requireAtLeastOneAbort && guard.routeAbortCount < 1) {
      throw new Error('Expected at least one aborted https://img.vietqr.io/** request');
    }
    return {
      route_scope: guard.scope,
      route_kept_active_after_step: guard.keptActive,
      route_abort_count: guard.routeAbortCount,
      vietqr_seen_count: guard.seenCount,
      vietqr_escaped_count: guard.escapedCount,
      vietqr_pending_count: pendingCount,
      vietqr_abort_failed_count: guard.abortFailedCount,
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
      throw new Error('Guard failed: invalid page URL after navigation');
    }
    if (currentOrigin !== expectedBase.origin) {
      throw new Error('Guard failed: page origin left http://127.0.0.1:8088');
    }
  }

  async function getPositiveDocumentTimeOrigin() {
    const val = await page.evaluate(() => (typeof performance !== 'undefined' ? performance.timeOrigin : null));
    if (typeof val !== 'number' || !Number.isFinite(val) || val <= 0) {
      throw new Error('Document performance.timeOrigin is missing or invalid');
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

  async function waitForSnapshot(predicate, errorMsg, timeoutMs = 15000, pollIntervalMs = 400) {
    const start = Date.now();
    while (Date.now() - start < timeoutMs) {
      const snap = await page.locator('body').ariaSnapshot();
      if (await predicate(snap)) {
        return snap;
      }
      await page.waitForTimeout(pollIntervalMs);
    }
    throw new Error(errorMsg);
  }

  async function settleInput() {
    const committed = await page.evaluate(() => Promise.race([
      new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true)))),
      new Promise(resolve => setTimeout(() => resolve(false), 5000)),
    ]));
    if (!committed) throw new Error('Input frame commit timed out');
  }

  async function enterInput(field, value, label) {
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
    throw new Error(`Input ${label} did not retain the typed value`);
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
        throw new Error('Guest home bootstrap timed out waiting for visible "Tài Khoản" tab');
      }
      await page.waitForTimeout(400);
    }
    await accountTab.waitFor({ state: 'visible', timeout: 10000 });
    await accountTab.click();

    await waitForSnapshot(
      snap => snap.includes('Bạn đang xem dưới dạng khách') && snap.includes('Đăng Nhập / Đăng Ký'),
      'Expected fresh guest state on Account tab before login'
    );

    const loginCta = page.getByRole('button', { name: 'Đăng Nhập / Đăng Ký' });
    await loginCta.waitFor({ state: 'visible', timeout: 10000 });
    await loginCta.click();

    const emailField = page.getByRole('textbox', { name: 'Email' });
    const passField = page.getByRole('textbox', { name: 'Mật khẩu' });
    await enterInput(emailField, email, 'email');
    await enterInput(passField, PASSWORD, 'password');
    await passField.press('Tab');
    await settleInput();
    if (await emailField.inputValue() !== email || await passField.inputValue() !== PASSWORD) {
      throw new Error('Login form did not retain both inputs before submission');
    }

    const submitBtn = page.getByRole('button', { name: 'Đăng Nhập', exact: true });
    await submitBtn.waitFor({ state: 'visible', timeout: 10000 });
    await submitBtn.click();

    await waitForSnapshot(
      snap => snap.includes(expectedIdentity) && snap.includes('Đã xác thực'),
      'Login failed: expected authenticated actor state not found in semantic snapshot'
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
        'Cohost session detail missing session title or "Tổng kết buổi"'
      );

      const summaryBtn = page.getByRole('button', { name: /^Tổng kết buổi/ });
      await summaryBtn.waitFor({ state: 'visible', timeout: 10000 });
      await summaryBtn.click();

      const summarySnap = await waitForSnapshot(
        snap =>
          snap.includes('Tổng kết buổi') &&
          snap.includes(SESSION_TITLE) &&
          snap.includes('Chỉ xem số lượng'),
        'Cohost summary screen missing title or "Chỉ xem số lượng"'
      );

      const hasPresent = /(?:Có mặt|Có mặt:)\s+2(?!\d)/.test(summarySnap);
      const hasAbsent = /(?:Vắng|Vắng:)\s+0(?!\d)/.test(summarySnap);
      const hasConfirmed = /(?:Đã xác nhận|Đã xác nhận:)\s+2(?!\d)/.test(summarySnap);
      if (!hasPresent || !hasAbsent || !hasConfirmed) {
        throw new Error('Cohost summary attendance counts mismatch: expected 2/0/2');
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
        throw new Error('Forbidden finance group, labels, currency, or amounts visible in Cohost summary');
      }

      const docOriginBeforeCopy = await getPositiveDocumentTimeOrigin();
      const copySummaryBtn = page.getByRole('button', { name: 'Sao chép tổng kết', exact: true });
      await copySummaryBtn.waitFor({ state: 'visible', timeout: 10000 });
      await copySummaryBtn.scrollIntoViewIfNeeded();
      await copySummaryBtn.click();

      await waitForSnapshot(
        snap => snap.includes('Đã sao chép tổng kết buổi.'),
        'Cohost copy confirmation snackbar "Đã sao chép tổng kết buổi." not found'
      );

      assertLoopbackOrigin();
      const docOriginAfterCopy = await getPositiveDocumentTimeOrigin();
      if (docOriginAfterCopy !== docOriginBeforeCopy) {
        throw new Error('Document timeOrigin changed unexpectedly during cohost_copy');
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
        'Guest A session detail missing session title or "Phần phí của tôi"'
      );

      if (
        guestDetailSnap.includes('Tổng kết buổi') ||
        guestDetailSnap.includes('Tài chính & thu tiền') ||
        guestDetailSnap.includes('Tài chính tổng hợp')
      ) {
        throw new Error('Forbidden management or summary visible in Guest A session detail');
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
        'Guest A finance screen missing fee summary, QR fallback message, or manual notice'
      );

      if (feeQrSnap.includes('Tài chính tổng hợp') || feeQrSnap.includes('Tổng kết buổi')) {
        throw new Error('Forbidden summary or aggregate finance visible in Guest A fee screen');
      }

      const hasDue = /Phải trả:?\s*100,000\s*VNĐ(?!\d)/.test(feeQrSnap);
      const hasPaid = /Đã trả:?\s*0\s*VNĐ(?!\d)/.test(feeQrSnap);
      const hasOutstanding = /Còn lại:?\s*100,000\s*VNĐ(?!\d)/.test(feeQrSnap);
      if (!hasDue || !hasPaid || !hasOutstanding) {
        throw new Error('Guest A own-fee mismatch: expected due=100000, paid=0, outstanding=100000');
      }

      if (guestGuard.escapedCount > 0 || guestGuard.abortFailedCount > 0) {
        throw new Error('VietQR request escaped context route block or abort failed');
      }
      if (guestGuard.routeAbortCount < 1) {
        throw new Error('Expected at least one aborted https://img.vietqr.io/** request');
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
        throw new Error('Guest A manual transfer fields did not match expected receiver details');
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
        'Snackbar "Đã sao chép Số tài khoản" not found after click'
      );

      if (page.url() !== SESSION_URL) {
        throw new Error('Unexpected URL change after clicking copy account number');
      }
      const docOriginAfterCopy = await getPositiveDocumentTimeOrigin();
      if (docOriginAfterCopy !== docOriginBeforeCopy) {
        throw new Error('Document timeOrigin changed unexpectedly during guest_copy_account');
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
        abort_count: step1VietqrBlock.route_abort_count,
        vietqr_block: step1VietqrBlock,
        recorded_console_summary: consoleSummary,
      };
    }

    // STEP === 'guest_copy_reference': NO navigation; verify persistent context route stayed active
    const guestStep2Guard = await ensureGuestContextVietqrGuard(true);
    if (guestStep2Guard.escapedCount > 0) {
      throw new Error('VietQR request escaped context route block before guest_copy_reference');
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
      'Guest A finance screen no longer active at start of guest_copy_reference'
    );
    if (step2FeeSnap.includes('Tài chính tổng hợp') || step2FeeSnap.includes('Tổng kết buổi')) {
      throw new Error('Forbidden summary or aggregate finance visible in Guest A fee screen');
    }

    const submitPaymentBtn2 = page.getByRole('button', { name: 'Tôi đã chuyển khoản', exact: true });
    await submitPaymentBtn2.waitFor({ state: 'visible', timeout: 5000 });

    const copyRefBtn = page.getByRole('button', { name: 'Sao chép Nội dung', exact: true });
    await copyRefBtn.waitFor({ state: 'visible', timeout: 10000 });
    await copyRefBtn.scrollIntoViewIfNeeded();
    await assertGuestStep2Continuity();
    await copyRefBtn.click();
    await assertGuestStep2Continuity();

    await waitForSnapshot(
      snap => snap.includes('Đã sao chép Nội dung'),
      'Snackbar "Đã sao chép Nội dung" not found after click'
    );

    const docOriginFinal = await assertGuestStep2Continuity();
    const step2VietqrBlock = await finalizeGuestVietqrBlock(guestStep2Guard, false);
    return {
      ok: true,
      step: STEP,
      document_time_origin: docOriginFinal,
      copy_clicked: true,
      url_origin: expectedBase.origin,
      session_id: SESSION_ID,
      payment_not_submitted: true,
      abort_count: step2VietqrBlock.route_abort_count,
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
    const cleanupFailures = [];
    // Persistent VietQR context route is intentionally retained until browser/session closes
    try {
      page.off('console', onConsole);
      page.off('pageerror', onPageError);
    } catch (_) {
      cleanupFailures.push('removeListeners');
    }
    if (cleanupFailures.length > 0) {
      throw new Error(`Cleanup failed: ${cleanupFailures.join(', ')}`);
    }
  }
}
