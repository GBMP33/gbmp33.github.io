/* Accès aux données. Deux versions avec les mêmes fonctions :
   - Supabase (base partagée entre les appareils)
   - démonstration (tout reste dans le navigateur) */
const uid = () => crypto.randomUUID();

function backSupabase() {
  if (!CFG.url || !CFG.key) throw new Error('config.js n’est pas encore rempli (adresse et clé Supabase)');
  const sb = window.supabase.createClient(CFG.url, CFG.key, {auth: {persistSession: true, autoRefreshToken: true, storageKey: 'reserves-auth'}});
  const ok = ({data, error}) => { if (error) throw error; return data; };
  const all = async (t, order, ch) => { let out = [], i = 0; for (;;) { let q = sb.from(t).select('*'); if (ch) q = q.eq('chantier_id', ch); const d = ok(await q.order(order).range(i, i + 999)); out = out.concat(d); if (d.length < 1000) return out; i += 1000; } };
  const st = () => sb.storage.from('reserves'); const rpc = async (n, a) => ok(await sb.rpc(n, a));
  let chan = null; const urls = {}; const stop = () => { if (chan) { sb.removeChannel(chan); chan = null; } };
  return {
    demo: false,
    async session() { const d = ok(await sb.auth.getSession()); return d.session && d.session.user.id; },
    onAuth(cb) { sb.auth.onAuthStateChange((ev, s) => setTimeout(() => cb(s && s.user.id), 0)); },
    async chantiers() { return rpc('liste_chantiers'); },
    async comptesDe(ch) { return rpc('liste_comptes', {p_ch: ch}); },
    async login(id, pin) { const d = await rpc('pin_login', {p_id: id, p_pin: pin}); if (!d || !d.ok) return (d && d.msg) || 'Code incorrect.';
      ok(await sb.auth.signInWithPassword({email: d.email, password: d.password})); return null; },
    async logout() { stop(); await sb.auth.signOut({scope: 'local'}); },
    async creerChantier(v) { return rpc('creer_chantier', {p_code: v.code, p_nom: v.nom, p_adresse: v.adresse, p_entreprise: v.ent, p_compte: v.compte, p_pin: v.pin, p_lots: v.lots}); },
    async codeCreation(neuf) { return rpc('code_creation', {p_renouveler: !!neuf}); },
    async chantierActif(id, a) { await rpc('chantier_actif', {p_ch: id, p_actif: a}); },
    async moi(id) { return ok(await sb.from('comptes').select('*').eq('id', id).maybeSingle()); },
    async mesChantiers() { return all('chantiers', 'nom'); },
    async compteurs() { return all('reserves', 'id'); },
    async load(ch) { const [plans, reserves, ents, comptes, chs] = await Promise.all([all('res_plans', 'id', ch), all('reserves', 'num', ch), all('entreprises', 'id', ch), all('comptes', 'id', ch), sb.from('chantiers').select('*').eq('id', ch).maybeSingle().then(ok)]); return {plans, reserves, ents, comptes, ch: chs}; },
    live(ch, cb) { stop(); chan = sb.channel('reserves-' + ch); for (const t of ['reserves', 'res_plans']) chan.on('postgres_changes', {event: '*', schema: 'public', table: t, filter: 'chantier_id=eq.' + ch}, cb); chan.subscribe(); },
    async updChantier(id, v) { ok(await sb.from('chantiers').update(v).eq('id', id)); },
    async upload(path, blob) { const {error} = await st().upload(path, blob, {contentType: blob.type}); if (error && !/already exists|duplicate/i.test(error.message)) throw error; }, // noms uniques : « existe déjà » = déjà envoyé lors d'un essai précédent
    async urls(paths) {
      const need = [...new Set(paths)].filter(p => !urls[p] || urls[p].t < Date.now() - 3e6);
      for (let i = 0; i < need.length; i += 100) for (const r of ok(await st().createSignedUrls(need.slice(i, i + 100), 3600)) || [])
        if (r.signedUrl && /^https:\/\//.test(r.signedUrl)) urls[r.path] = {u: r.signedUrl, t: Date.now()};
      return Object.fromEntries(paths.filter(p => urls[p]).map(p => [p, urls[p].u]));
    },
    async remove(paths) { if (paths.length) ok(await st().remove(paths)); },
    async addPlans(l) { ok(await sb.from('res_plans').insert(l)); },
    async updPlan(id, v) { ok(await sb.from('res_plans').update(v).eq('id', id)); },
    async delPlan(id) { ok(await sb.from('res_plans').delete().eq('id', id)); },
    async addReserve(r) { return ok(await sb.from('reserves').insert(r).select().single()); },
    async updReserve(id, p) { await rpc('reserve_modifier', {p_id: id, p}); },
    async delReserve(id) { ok(await sb.from('reserves').delete().eq('id', id)); },
    async action(id, a, texte, photos) { await rpc('reserve_action', {p_id: id, p_action: a, p_texte: texte || '', p_photos: photos || []}); },
    async histo(id) { return ok(await sb.from('reserve_histo').select('*').eq('reserve_id', id).order('at')); },
    async addEnt(v) { ok(await sb.from('entreprises').insert(v)); },
    async updEnt(id, v) { ok(await sb.from('entreprises').update(v).eq('id', id)); },
    async delEnt(id) { ok(await sb.from('entreprises').delete().eq('id', id)); },
    async addCompte(ch, v) { return rpc('creer_compte', {p_ch: ch, p_ent: v.ent, p_nom: v.nom, p_role: v.role, p_pin: v.pin}); },
    async updCompte(id, v) { await rpc('modifier_compte', {p_id: id, p_ent: v.ent, p_nom: v.nom, p_role: v.role, p_actif: v.actif, p_pin: v.pin || null}); },
    async delCompte(id) { await rpc('supprimer_compte', {p_id: id}); }
  };
}

function backDemo() {
  let D = null, me = null; const obj = {};
  const idb = () => new Promise((res, rej) => { const r = indexedDB.open('reserves-demo', 1); r.onupgradeneeded = () => r.result.createObjectStore('s'); r.onsuccess = () => res(r.result); r.onerror = () => rej(r.error); });
  const get = async () => { try { const db = await idb(); return await new Promise((res, rej) => { const q = db.transaction('s').objectStore('s').get('d2'); q.onsuccess = () => res(q.result); q.onerror = rej; }); } catch (e) { return null; } };
  const put = async () => { try { const db = await idb(); db.transaction('s', 'readwrite').objectStore('s').put(D, 'd2'); } catch (e) {} };
  const E = id => D.ents.find(e => e.id === id), C = id => D.comptes.find(c => c.id === id), H = id => D.chs.find(h => h.id === id), now = () => new Date().toISOString(), day = n => new Date(Date.now() + n * 864e5);
  const moi = () => C(me), nomDe = c => c.nom + (c.entreprise_id ? ` (${E(c.entreprise_id).nom})` : ''), isA = ch => { const m = moi(); return m && (m.role === 'super' || (m.role === 'admin' && m.chantier_id === ch)); }, adm = ch => { if (!isA(ch)) throw new Error('Réservé à l’administrateur du chantier.'); };
  const code = () => Array.from(crypto.getRandomValues(new Uint8Array(10)), b => 'ABCDEFGHJKMNPQRSTUVWXYZ23456789AB'[b % 32]).join('');
  const pinOk = (p, n) => { if (!new RegExp(`^\\d{${n}}$`).test(p)) throw new Error(`Le code doit comporter ${n} chiffres.`); };
  const cv = (w, h, f) => new Promise(r => { const c = document.createElement('canvas'); c.width = w; c.height = h; const x = c.getContext('2d'); x.fillStyle = '#fff'; x.fillRect(0, 0, w, h); f(x); c.toBlob(r, 'image/png'); });
  const facade = () => cv(1500, 1500, x => {
    x.strokeStyle = '#222'; x.lineWidth = 5; x.strokeRect(150, 120, 1200, 1260); x.lineWidth = 2; x.font = '26px Arial'; x.fillStyle = '#444';
    for (let n = 0; n < 8; n++) { const y = 1380 - 157.5 * (n + 1); x.beginPath(); x.moveTo(150, y); x.lineTo(1350, y); x.stroke(); x.fillText(n ? 'R+' + n : 'RDC', 70, y + 90);
      for (let i = 0; i < 6; i++) { x.fillStyle = '#dfe8f5'; x.fillRect(205 + i * 190, y + 35, 110, 105); x.strokeRect(205 + i * 190, y + 35, 110, 105); x.beginPath(); x.moveTo(260 + i * 190, y + 35); x.lineTo(260 + i * 190, y + 140); x.stroke(); x.fillStyle = '#444'; } }
    x.font = 'bold 34px Arial'; x.fillText('Façade d’exemple (schéma, pas un plan du projet)', 150, 75); x.beginPath(); x.moveTo(40, 1380); x.lineTo(1460, 1380); x.lineWidth = 6; x.stroke(); });
  const photo = (t, c) => cv(900, 675, x => { x.fillStyle = c; x.fillRect(0, 0, 900, 675); x.fillStyle = '#fff'; x.font = 'bold 54px Arial'; x.textAlign = 'center'; x.fillText('Photo d’exemple', 450, 320); x.font = '38px Arial'; x.fillText(t, 450, 390); });
  async function seed() {
    D = {files: {}, histo: [], code: code(), chs: [], ents: [], comptes: [{id: 'super', nom: 'Administrateur général', role: 'super', actif: true, pin: '123456', chantier_id: null, entreprise_id: null}], plans: [], reserves: []};
    const h = (id, nom, adresse) => D.chs.push({id, nom, adresse, lots: {...LOTS_DEFAUT}, actif: true, dernier_num: 0}), e = (id, ch, nom, lots) => D.ents.push({id, chantier_id: ch, nom, lots}), c = (id, ch, ent, nom, role) => D.comptes.push({id, chantier_id: ch, entreprise_id: ent, nom, role, actif: true, pin: '1234'});
    h('t', 'Résidence Le Treuil', '3 Rue Brascassat, 33800 Bordeaux'); h('x', 'Chantier d’exemple', '');
    e('gbmp', 't', 'GBMP', ['01', '09']); e('enelat', 't', 'ENELAT', ['12']); e('gdr', 't', 'GDR', ['06']); e('gbe', 't', 'GBE', ['13A', '13B']); e('afs', 't', 'AFS', ['10']); e('pso', 't', 'PSO', ['11']); e('gbx', 'x', 'GBMP', ['01']);
    c('c1', 't', 'gbmp', 'Conducteur de travaux', 'admin'); c('c2', 't', 'gbmp', 'Chef de chantier', 'admin'); c('c3', 't', 'gbe', 'Compte 1', 'saisie'); c('c4', 't', 'gbe', 'Compte 2', 'saisie'); c('c5', 't', 'enelat', 'Compte 1', 'saisie'); c('c6', 't', 'gdr', 'Compte 1', 'saisie'); c('c7', 't', null, 'Consultation', 'cons'); c('c8', 'x', 'gbx', 'Conducteur de travaux', 'admin');
    const file = async u => { const r = await fetch(u); if (!r.ok) throw new Error('Plan d’exemple introuvable'); return new Blob([await r.arrayBuffer()], {type: 'image/png'}); };
    D.files['t/plans/rdc'] = await file('exemple/A_rdc.png'); D.files['t/plans/cou'] = await file('exemple/A_courant.png'); D.files['t/plans/fac'] = await facade();
    const P = async (id, nom, type, ordre, path) => { const b = await createImageBitmap(D.files[path]); D.plans.push({id, chantier_id: 't', nom, type, tour: 'Tour A', ordre, path, w: b.width, h: b.height}); };
    await P('p2', 'R+2', 'etage', 2, 't/plans/cou'); await P('p0', 'RDC', 'etage', 0, 't/plans/rdc'); await P('pf', 'Façade d’exemple', 'facade', 100, 't/plans/fac');
    const adm = 'Conducteur de travaux (GBMP)';
    const R = (plan, x, y, d, lieu, en, lot, ech, st, ph) => { const id = uid(), num = ++H('t').dernier_num, cr = day(-9 + num).toISOString();
      const r = {id, chantier_id: 't', num, plan_id: plan, x, y, description: d, lieu, entreprise_id: en, entreprise_nom: en ? E(en).nom : null, lot, echeance: ech == null ? null : localISO(day(ech)), statut: st, photos: [], photos_apres: [], created_nom: adm, created_at: cr, faite_at: st !== 'ouverte' ? day(-1).toISOString() : null, levee_at: st === 'levee' ? now() : null, levee_nom: st === 'levee' ? adm : null};
      D.reserves.push(r); D.histo.push({reserve_id: id, action: 'création', texte: '', nom: adm, at: cr});
      if (st !== 'ouverte') D.histo.push({reserve_id: id, action: 'faite', texte: 'Repris.', nom: `Compte 1 (${r.entreprise_nom})`, at: r.faite_at}); if (st === 'levee') D.histo.push({reserve_id: id, action: 'lever', texte: '', nom: adm, at: r.levee_at});
      (ph || []).forEach(([k, b], i) => { const p = `t/photos/${id}/${k}${i}.png`; D.files[p] = b; r[k].push(p); }); };
    const av = await photo('avant reprise', '#8a5a44'), ap = await photo('après reprise', '#3f6b52');
    R('p2', .125, .405, 'Joint silicone de la baignoire à reprendre', 'A09 · Salle de bain', 'gbe', '13B', 5, 'ouverte', [['photos', av]]);
    R('p2', .647, .402, 'Porte palière : réglage de la gâche, la porte frotte en partie basse', 'A10 · Entrée', 'gdr', '06', -2, 'ouverte');
    R('p2', .507, .731, 'Module MTA : trappe de visite manquante', 'A11 · Cuisine', 'gbe', '13A', 8, 'faite', [['photos', av], ['photos_apres', ap]]);
    R('p2', .297, .85, 'Coulure de peinture sur la plinthe', 'A12 · Séjour', 'pso', '11', null, 'levee', [['photos', av], ['photos_apres', ap]]);
    R('p2', .463, .55, 'Nez de marche contrasté décollé', 'Palier R+2', 'afs', '10', 3, 'ouverte');
    R('pf', .30, .42, 'Impact sur l’enduit entre deux fenêtres', 'R+4', null, '05', 10, 'ouverte');
  }
  const url = p => obj[p] || (D.files[p] && (obj[p] = URL.createObjectURL(D.files[p])));
  const sup = () => { if (!moi() || moi().role !== 'super') throw new Error('Réservé à l’administrateur général.'); };
  const cl = x => structuredClone(x), chk = (ch, v) => { if (v.role === 'saisie' && !v.ent) throw new Error('Choisissez l’entreprise.'); if (!v.nom) throw new Error('Nom obligatoire.'); };
  return {
    demo: true,
    async session() { D = await get(); if (!D || !D.chs) { await seed(); await put(); } try { me = sessionStorage.getItem('reserves-demo-me'); } catch (e) {} if (!C(me)) me = null; return me; }, onAuth() {},
    async reset() { await seed(); for (const k in obj) delete obj[k]; me = null; await put(); await this.logout(); },
    async chantiers() { return cl(D.chs.filter(h => h.actif)).sort((a, b) => a.nom.localeCompare(b.nom)); },
    async comptesDe(ch) { return D.comptes.filter(c => c.actif && c.chantier_id === ch).map(c => ({id: c.id, nom: c.nom, entreprise: c.entreprise_id ? E(c.entreprise_id).nom : null, code_len: c.pin.length})); },
    async login(id, pin) { if (C(id).pin !== pin) return 'Code incorrect.'; me = id; try { sessionStorage.setItem('reserves-demo-me', id); } catch (e) {} return null; },
    async logout() { me = null; try { sessionStorage.removeItem('reserves-demo-me'); } catch (e) {} },
    async creerChantier(v) { if (v.code.toUpperCase().replace(/[^A-Z0-9]/g, '') !== D.code) throw new Error('Code de création incorrect ou déjà utilisé.'); if (D.chs.some(h => h.nom.toLowerCase() === v.nom.toLowerCase())) throw new Error('Un chantier porte déjà ce nom.'); pinOk(v.pin, 4);
      const h = uid(), e = uid(); D.chs.push({id: h, nom: v.nom, adresse: v.adresse, lots: v.lots, actif: true, dernier_num: 0}); D.ents.push({id: e, chantier_id: h, nom: v.ent, lots: []}); D.comptes.push({id: uid(), chantier_id: h, entreprise_id: e, nom: v.compte, role: 'admin', actif: true, pin: v.pin}); D.code = code(); await put(); return h; },
    async codeCreation(neuf) { sup(); if (neuf) { D.code = code(); await put(); } return D.code; }, async chantierActif(id, a) { sup(); H(id).actif = a; await put(); },
    async moi(id) { return cl(C(id)); }, async mesChantiers() { return cl(D.chs); }, async compteurs() { return cl(D.reserves); },
    async load(ch) { const m = moi(); const f = l => l.filter(x => x.chantier_id === ch); return cl({plans: f(D.plans), ents: f(D.ents), comptes: isA(ch) ? f(D.comptes) : [m], ch: H(ch), reserves: f(D.reserves).filter(r => m.role !== 'saisie' || r.entreprise_id === m.entreprise_id)}); },
    live() {}, async updChantier(id, v) { adm(id); Object.assign(H(id), v); await put(); },
    async upload(p, b) { D.files[p] = b; await put(); }, async urls(l) { return Object.fromEntries(l.map(p => [p, url(p)]).filter(x => x[1])); }, async remove(l) { l.forEach(p => { delete D.files[p]; delete obj[p]; }); await put(); },
    async addPlans(l) { D.plans.push(...l.map(p => ({id: uid(), ...p}))); await put(); }, async updPlan(id, v) { Object.assign(D.plans.find(p => p.id === id), v); await put(); }, async delPlan(id) { D.plans = D.plans.filter(p => p.id !== id); await put(); },
    async addReserve(r) { adm(r.chantier_id); const nm = nomDe(moi()), n = {...r, num: ++H(r.chantier_id).dernier_num, statut: 'ouverte', photos_apres: [], entreprise_nom: r.entreprise_id ? E(r.entreprise_id).nom : null, created_nom: nm, created_at: now()}; D.reserves.push(n); D.histo.push({reserve_id: n.id, action: 'création', texte: '', nom: nm, at: now()}); await put(); return cl(n); },
    async updReserve(id, p) { const r = D.reserves.find(r => r.id === id); adm(r.chantier_id); Object.assign(r, p, {entreprise_nom: p.entreprise_id ? E(p.entreprise_id).nom : null}); D.histo.push({reserve_id: id, action: 'modification', texte: '', nom: nomDe(moi()), at: now()}); await put(); },
    async delReserve(id) { D.reserves = D.reserves.filter(r => r.id !== id); await put(); },
    async action(id, a, t, ph) { const r = D.reserves.find(r => r.id === id), n = nomDe(moi()); if (a === 'lever' || a === 'rouvrir') adm(r.chantier_id);
      if (a === 'faite') { r.statut = 'faite'; r.faite_at = now(); } if (a === 'annuler' || a === 'rouvrir') { r.statut = 'ouverte'; r.faite_at = r.levee_at = r.levee_nom = null; } if (a === 'lever') { r.statut = 'levee'; r.levee_at = now(); r.levee_nom = n; }
      r.photos_apres.push(...(ph || [])); D.histo.push({reserve_id: id, action: a, texte: t || '', nom: n, at: now()}); await put(); },
    async histo(id) { return D.histo.filter(h => h.reserve_id === id); },
    async addEnt(v) { adm(v.chantier_id); if (D.ents.some(e => e.chantier_id === v.chantier_id && e.nom.toLowerCase() === v.nom.toLowerCase())) throw new Error('entreprises_nom'); D.ents.push({id: uid(), ...v}); await put(); }, async updEnt(id, v) { Object.assign(E(id), v); await put(); },
    async delEnt(id) { if (D.comptes.some(c => c.entreprise_id === id)) throw new Error('Supprimez d’abord ses comptes.'); D.reserves.forEach(r => { if (r.entreprise_id === id) r.entreprise_id = null; }); D.ents = D.ents.filter(e => e.id !== id); await put(); },
    async addCompte(ch, v) { adm(ch); chk(ch, v); pinOk(v.pin, 4); D.comptes.push({id: uid(), chantier_id: ch, entreprise_id: v.ent, nom: v.nom, role: v.role, actif: true, pin: v.pin}); await put(); },
    async updCompte(id, v) { const c = C(id); adm(c.chantier_id); chk(c.chantier_id, v); if (v.pin) { pinOk(v.pin, c.pin.length); c.pin = v.pin; } Object.assign(c, {entreprise_id: v.ent, nom: v.nom, role: v.role, actif: v.actif}); await put(); },
    async delCompte(id) { adm(C(id).chantier_id); D.comptes = D.comptes.filter(c => c.id !== id); await put(); }
  };
}
