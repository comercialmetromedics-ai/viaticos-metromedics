"""Portal: accesos por módulo, hotel con fechas, caja menor, cuentas de cobro y facturación (Supabase simulado)."""
import json, re
src = open('/home/claude/viaticos/test/ui_test.py').read()
exec(src[:src.index("errs = []")])
F = '00000000-0000-0000-0000-00000000000f'
DB['perfiles'].append({'id': F, 'nombre': 'Laura Facturación', 'email': 'f@m.co', 'rol': 'tecnico', 'activo': True, 'created_at': '2026-11-01T10:00:00Z'})
DB['accesos'] = [{'usuario': C, 'modulo': 'via', 'nivel': 'usuario'}, {'usuario': C, 'modulo': 'evi', 'nivel': 'usuario'}, {'usuario': F, 'modulo': 'fac', 'nivel': 'usuario'}, {'usuario': J, 'modulo': 'caj', 'nivel': 'usuario'}]
DB['caja_entradas'] = [{'id': 1, 'fecha': hoy, 'monto': 500000, 'origen': 'Reposición de caja', 'nota': None, 'soporte_path': None, 'creado_por': A, 'created_at': hoy + 'T14:00:00Z'}]
DB['config'][0]['caja_minimo'] = 450000
for p_ in DB['perfiles']:
    if p_['id'] == J: p_['activo'] = True
for k in DB['conceptos']:
    k.update(tope_base=10000, rut_modo='no', anexo_nombre=None, anexo_modo='no', pide_retencion=False, retencion_pct=None, retencion_base=None, en_viaticos=True, en_caja=True)
for r in DB['reportes']:
    r.update(rut_pendiente=False, anexo_pendiente=False, anexo_path=None, retencion=None, retencion_valor=None, retencion_nota=None, hospedaje_desde=None, hospedaje_hasta=None,
             doc_soporte_num=None, doc_soporte_at=None, doc_soporte_por=None, revisado_at=r.get('revisado_at') or hoy + 'T15:00:00Z', revisado_por=A)
DB['reportes'][0].update(estado='aprobado', aprobado=DB['reportes'][0]['monto'])
DB['caja_menor'] = []; DB['cuentas_cobro'] = []; DB['servicios'] = []; DB['inventarios'] = []; DB['avance_inventarios'] = []
rpcs = []
base = handler
def h2(route, req):
    u = urlparse(req.url)
    hdr = {'content-type': 'application/json', 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-expose-headers': 'content-range'}
    m = re.match(r'/rest/v1/rpc/(\w+)', u.path)
    if m and req.method == 'POST':
        b = json.loads(req.post_data or '{}'); rpcs.append((m.group(1), b))
        if m.group(1) == 'registrar_doc_soporte':
            for r in DB['reportes']:
                if r['id'] == b['p_id']: r.update(doc_soporte_num=b['p_numero'], doc_soporte_at=hoy + 'T21:00:00Z', doc_soporte_por=USER)
        if m.group(1) == 'generar_cuenta_cobro':
            for c in DB['cuentas_cobro']:
                if c['id'] == b['p_id']: c.update(siigo_numero=b['p_numero'], generada_at=hoy + 'T21:00:00Z', generada_por=USER)
        return route.fulfill(status=204, headers=hdr, body='')
    if req.method == 'POST' and u.path in ('/rest/v1/caja_menor', '/rest/v1/cuentas_cobro', '/rest/v1/accesos', '/rest/v1/caja_entradas'):
        b = json.loads(req.post_data or '{}'); b = b if isinstance(b, list) else [b]
        t = u.path.split('/')[-1]
        for x in b:
            if t == 'accesos':
                DB['accesos'] = [a for a in DB['accesos'] if not (a['usuario'] == x['usuario'] and a['modulo'] == x['modulo'])] + [x]; continue
            x.update(id=len(DB[t]) + 1, creado_por=USER, created_at=hoy + 'T20:00:00Z')
            if t == 'cuentas_cobro': x.update(siigo_numero=None, generada_at=None, generada_por=None, anulada=False)
            DB[t].append(x)
        print('POST', t, b)
        return route.fulfill(status=201, headers=hdr, body=json.dumps(b))
    if req.method == 'POST' and u.path == '/rest/v1/conceptos':
        x = json.loads(req.post_data or '{}'); x.setdefault('activo', True); x.setdefault('subtipos', []); DB['conceptos'].append(x); print('POST concepto', x['id'])
        return route.fulfill(status=201, headers=hdr, body=json.dumps([x]))
    return base(route, req)

def ctx_de(b, uid, w, extra=''):
    global USER; USER = uid
    ctx = b.new_context(viewport={'width': w, 'height': 900}); ctx.route('https://x.supabase.co/**', h2)
    ctx.add_init_script(f"localStorage.setItem('sb-x-auth-token', {json.dumps(sesion(uid))}); {extra}")
    pg = ctx.new_page(); pg.on('pageerror', lambda e: errs.append(f'{uid[-1]}: {e}')); return ctx, pg

errs = []
with sync_playwright() as p:
    b = p.chromium.launch()
    # 1) Técnico: ve Viáticos y Evidencias; reporta hotel con fechas
    ctx, pg = ctx_de(b, C, 390)
    pg.goto('http://localhost:4173/'); pg.wait_for_selector('text=¿A qué módulo quieres entrar?', timeout=8000)
    print('tec módulos:', pg.locator('.modcard b').all_inner_texts()); pg.screenshot(path='/tmp/p1.png')
    pg.click('.modcard:has-text("Viáticos")'); pg.wait_for_selector('text=Hola, Carlos')
    pg.click('text=+ Nuevo reporte de viáticos'); pg.fill('#oq', '1241'); pg.click('text=MMCS-1241'); pg.wait_for_selector('#f-c')
    pg.click('.fch button:has-text("Hoy")'); pg.select_option('#f-c', 'hotel')
    import datetime; d0 = (datetime.date.today() - datetime.timedelta(days=2)).isoformat()
    pg.fill('#f-hd', d0); pg.fill('#f-hh', hoy); pg.fill('#f-m', '300000'); pg.click('text=Sí, electrónica')
    pg.set_input_files('.up input', files=[{'name': 'f.png', 'mimeType': 'image/png', 'buffer': b'\x89PNG\r\n'}]); pg.wait_for_timeout(300)
    pg.locator('#f-hd').scroll_into_view_if_needed(); pg.screenshot(path='/tmp/p2.png')
    pg.click('text=Enviar reporte'); pg.wait_for_selector('text=Reporte enviado', timeout=8000)
    rr = DB['reportes'][-1]; print('hotel enviado:', rr.get('hospedaje_desde'), rr.get('hospedaje_hasta'), rr.get('noches'))
    ctx.close()
    # 2) Facturación: solo un módulo → entra directo
    ctx, pg = ctx_de(b, F, 1280)
    pg.goto('http://localhost:4173/'); pg.wait_for_selector('text=Viáticos · documento soporte', timeout=8000); pg.screenshot(path='/tmp/p3.png', full_page=True)
    pg.locator('.siigo input').first.fill('DS-0101'); pg.locator('.siigo button').first.click(); pg.wait_for_timeout(600)
    ctx.close()
    # 3) Superadmin: módulos, usuarios, caja menor, cuentas de cobro, seguimiento
    ctx, pg = ctx_de(b, A, 1366)
    pg.goto('http://localhost:4173/'); pg.wait_for_selector('text=¿A qué módulo quieres entrar?', timeout=8000)
    print('admin módulos:', pg.locator('.modcard b').all_inner_texts()); pg.screenshot(path='/tmp/p4.png')
    pg.click('.modcard:has-text("Usuarios y accesos")'); pg.wait_for_selector('text=Administrador general'); pg.screenshot(path='/tmp/p5.png', full_page=True)
    pg.locator('select[aria-label="Facturación de Carlos Pérez"]').select_option('usuario'); pg.wait_for_timeout(400)
    pg.click('text=‹ Módulos'); pg.click('.modcard:has-text("Viáticos")'); pg.wait_for_selector('.tabs')
    pg.click('.tabs button:has-text("Cuentas de cobro")'); pg.wait_for_selector('#cc-b')
    pg.fill('#cc-b', 'Pedro Gómez'); pg.fill('#cc-d', '1020304050'); pg.fill('#cc-v', '350000'); pg.fill('#cc-c', 'Servicio de transporte')
    pg.click('button.big:has-text("Enviar a facturación")'); pg.wait_for_timeout(600); pg.screenshot(path='/tmp/p7.png', full_page=True)
    pg.click('.tabs button:has-text("Facturación")'); pg.wait_for_timeout(700); pg.screenshot(path='/tmp/p8.png', full_page=True)
    pg.click('.tabs button:has-text("Aprobados")'); pg.wait_for_timeout(600); pg.screenshot(path='/tmp/p9.png', full_page=True)
    pg.click('.tabs button:has-text("Indicadores")'); pg.wait_for_timeout(600); pg.screenshot(path='/tmp/p10.png', full_page=True)
    ctx.close()
    # 4) Comercial con caja menor (usuario): entra directo, registra flete
    ctx, pg = ctx_de(b, J, 390)
    pg.goto('http://localhost:4173/'); pg.wait_for_selector('text=Dinero disponible en caja menor', timeout=8000)
    pg.select_option('#cm-c', 'transporte'); pg.fill('#cm-m', '80000'); pg.fill('#cm-e', 'Servientrega'); pg.fill('#cm-d', 'Envío equipos a Cali')
    pg.click('button.big:has-text("Registrar gasto")'); pg.wait_for_timeout(700); pg.screenshot(path='/tmp/p11.png', full_page=True)
    ctx.close()
    # 5) Admin en caja: entrada
    ctx, pg = ctx_de(b, A, 1366, "sessionStorage.setItem('modulo','caj')")
    pg.goto('http://localhost:4173/'); pg.wait_for_selector('text=Dinero disponible en caja menor', timeout=8000)
    pg.click('text=Registrar entrada'); pg.fill('#ce-m', '300000'); pg.fill('#ce-o', 'Reposición de caja'); pg.click('button.big:has-text("Registrar entrada")'); pg.wait_for_timeout(700)
    pg.screenshot(path='/tmp/p12.png', full_page=True)
    ctx.close()
print('RPCS', [r[0] for r in rpcs]); print('accesos C:', [a for a in DB['accesos'] if a['usuario'] == C]); print('ERRS', errs)
