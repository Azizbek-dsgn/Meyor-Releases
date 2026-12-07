(function () {
  'use strict';
  var SUPABASE_URL = 'https://jqlqsejoblnzxbnwpvvr.supabase.co';
  var SUPABASE_KEY = 'sb_publishable_pq37FeIF6hrDR4RYizeTtw_luRhsmPI';
  var $ = function (id) { return document.getElementById(id); };
  var SECTIONS = ['loading', 'error', 'signin', 'email', 'code', 'consent', 'done'];
  var authId = new URLSearchParams(location.search).get('authorization_id');
  var sb = null;
  var email = '';
  var pendingRedirect = false;

  function show(name) {
    SECTIONS.forEach(function (s) { $('s-' + s).hidden = s !== name; });
  }
  function fail(text) { $('error-text').textContent = text; show('error'); }
  function msg(id, text) { var el = $(id); el.textContent = text || ''; el.hidden = !text; }
  function busy(on) {
    Array.prototype.forEach.call(document.querySelectorAll('.btn'), function (b) { b.disabled = on; });
  }
  // Only ever called with a redirect_url returned by Supabase.
  function go(url) {
    pendingRedirect = true;
    show('done');
    location.assign(url);
  }

  async function loadDetails() {
    show('loading');
    var res;
    try { res = await sb.auth.oauth.getAuthorizationDetails(authId); }
    catch (e) { res = { error: e }; }
    if (res.error || !res.data) {
      return fail('Ruxsat so‘rovini yuklab bo‘lmadi. Havola eskirgan bo‘lishi mumkin — ilovadan qaytadan urinib ko‘ring.');
    }
    var d = res.data;
    if (d.redirect_url) return go(d.redirect_url); // already consented
    $('client-name').textContent = (d.client && d.client.name) || 'Noma’lum ilova';
    $('user-email').textContent = (d.user && d.user.email) || email || '';
    msg('consent-msg', '');
    show('consent');
  }

  async function decide(kind) {
    busy(true); msg('consent-msg', '');
    var res;
    try {
      res = kind === 'allow'
        ? await sb.auth.oauth.approveAuthorization(authId, { skipBrowserRedirect: true })
        : await sb.auth.oauth.denyAuthorization(authId, { skipBrowserRedirect: true });
    } catch (e) { res = { error: e }; }
    busy(false);
    if (res.error || !res.data || !res.data.redirect_url) {
      return msg('consent-msg', 'Amalni bajarib bo‘lmadi. Birozdan keyin qaytadan urinib ko‘ring.');
    }
    go(res.data.redirect_url);
  }

  async function init() {
    if (!authId) {
      return fail('Havola noto‘g‘ri yoki eskirgan. Iltimos, ilovadan qaytadan ulanishni boshlang.');
    }
    if (!window.supabase || !window.supabase.createClient) {
      return fail('Sahifani yuklab bo‘lmadi. Internetni tekshirib, qayta urinib ko‘ring.');
    }
    sb = window.supabase.createClient(SUPABASE_URL, SUPABASE_KEY, {
      auth: { flowType: 'pkce', detectSessionInUrl: true, persistSession: true, autoRefreshToken: true }
    });
    var s;
    try { s = await sb.auth.getSession(); } catch (e) { s = { data: {} }; }
    var session = s.data && s.data.session;
    if (!session) { show('signin'); return; }
    email = (session.user && session.user.email) || '';
    // drop the OAuth ?code= from the address bar, keep authorization_id
    if (new URLSearchParams(location.search).has('code')) {
      history.replaceState(null, '', location.pathname + '?authorization_id=' + encodeURIComponent(authId));
    }
    loadDetails();
  }

  $('btn-google').addEventListener('click', async function () {
    msg('signin-msg', ''); busy(true);
    var res;
    try {
      res = await sb.auth.signInWithOAuth({
        provider: 'google',
        options: { redirectTo: location.origin + location.pathname + '?authorization_id=' + encodeURIComponent(authId) }
      });
    } catch (e) { res = { error: e }; }
    if (res.error) {
      busy(false);
      msg('signin-msg', 'Google orqali kirish hozircha ishlamayapti. Email kodi bilan kiring.');
    }
  });
  $('btn-email').addEventListener('click', function () { msg('email-msg', ''); show('email'); $('in-email').focus(); });
  $('back-email').addEventListener('click', function () { show('signin'); });
  $('back-code').addEventListener('click', function () { show('email'); });

  $('f-email').addEventListener('submit', async function (ev) {
    ev.preventDefault();
    var v = $('in-email').value.trim();
    if (!v) return;
    msg('email-msg', ''); busy(true);
    var res;
    try { res = await sb.auth.signInWithOtp({ email: v, options: { shouldCreateUser: true } }); }
    catch (e) { res = { error: e }; }
    busy(false);
    if (res.error) return msg('email-msg', 'Kodni yuborib bo‘lmadi. Emailni tekshirib, qaytadan urinib ko‘ring.');
    email = v;
    $('code-to').textContent = v;
    $('in-code').value = '';
    msg('code-msg', '');
    show('code');
    $('in-code').focus();
  });

  $('f-code').addEventListener('submit', async function (ev) {
    ev.preventDefault();
    var token = $('in-code').value.trim();
    if (!/^\d{6}$/.test(token)) return msg('code-msg', 'Kod 6 ta raqamdan iborat bo‘lishi kerak.');
    msg('code-msg', ''); busy(true);
    var res;
    try { res = await sb.auth.verifyOtp({ email: email, token: token, type: 'email' }); }
    catch (e) { res = { error: e }; }
    busy(false);
    if (res.error || !res.data || !res.data.session) return msg('code-msg', 'Kod noto‘g‘ri yoki eskirgan. Qaytadan urinib ko‘ring.');
    loadDetails();
  });

  $('btn-allow').addEventListener('click', function () { decide('allow'); });
  $('btn-deny').addEventListener('click', function () { decide('deny'); });
  $('btn-switch').addEventListener('click', async function () {
    try { await sb.auth.signOut(); } catch (e) { /* ignore */ }
    email = '';
    show('signin');
  });

  init().catch(function () { if (!pendingRedirect) fail('Kutilmagan xatolik. Sahifani yangilab ko‘ring.'); });
})();
