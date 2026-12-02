import { useEffect, useMemo, useState } from 'react'
import { useApp } from '../lib/store'
import { msgError, sb } from '../lib/sb'
import { subirSoporte } from '../lib/img'
import type { CajaEntrada, CajaMenor as Gasto } from '../lib/types'
import { descargarCSV, fdate, fhora, fmt, miles, num, ymd } from '../lib/util'
import { Archivo, Cargando, Modulos, Soporte, Subir, Tag, Vacio } from '../ui'
import type { Modulo } from '../ui'

const mesDe = (f: string) => f.slice(0, 7)
const nomMes = (m: string) => new Date(m + '-15T12:00:00-05:00').toLocaleDateString('es-CO', { month: 'long', year: 'numeric' })
type Mov = { tipo: 'e' | 'g'; id: number; fecha: string; created_at: string; monto: number; texto: string; detalle: string; soporte: string | null; por: string; g?: Gasto; e?: CajaEntrada }

/** Módulo Caja menor: entradas de dinero, gastos y saldo disponible */
export default function CajaApp({ onModulo }: { onModulo?: (m: Modulo | null) => void }) {
  const app = useApp()
  const admin = app.acc.caj === 'admin'
  const [gastos, setGastos] = useState<Gasto[] | null>(null)
  const [entradas, setEntradas] = useState<CajaEntrada[]>([])
  const [mes, setMes] = useState(mesDe(ymd()))
  const [form, setForm] = useState<'g' | 'e'>('g')
  const [rec, setRec] = useState(0)

  useEffect(() => {
    Promise.all([
      sb.from('caja_menor').select('*').order('fecha').order('id').limit(10000),
      sb.from('caja_entradas').select('*').order('fecha').order('id').limit(10000)
    ]).then(([a, b]) => { setGastos(a.data || []); setEntradas(b.data || []) })
  }, [rec])
  useEffect(() => {
    const ch = sb.channel('caja').on('postgres_changes', { event: '*', schema: 'public', table: 'caja_menor' }, () => setRec(x => x + 1))
      .on('postgres_changes', { event: '*', schema: 'public', table: 'caja_entradas' }, () => setRec(x => x + 1)).subscribe()
    return () => { sb.removeChannel(ch) }
  }, [])

  const movs: Mov[] = useMemo(() => [
    ...entradas.map(e => ({ tipo: 'e' as const, id: e.id, fecha: e.fecha, created_at: e.created_at, monto: e.monto, texto: e.origen, detalle: e.nota || '', soporte: e.soporte_path, por: e.creado_por, e })),
    ...(gastos || []).map(g => ({ tipo: 'g' as const, id: g.id, fecha: g.fecha, created_at: g.created_at, monto: g.monto, texto: app.concepto(g.concepto_id)?.nombre || g.concepto_id,
      detalle: [g.entregado_a && `Entregado a ${g.entregado_a}`, g.descripcion].filter(Boolean).join(' · '), soporte: g.soporte_path, por: g.creado_por, g }))
  ].sort((a, b) => a.fecha.localeCompare(b.fecha) || a.created_at.localeCompare(b.created_at)), [entradas, gastos, app])

  const saldo = movs.reduce((s, m) => s + (m.tipo === 'e' ? m.monto : -m.monto), 0)
  const minimo = app.config?.caja_minimo || 0
  const bajo = minimo > 0 && saldo < minimo
  const inicial = movs.filter(m => mesDe(m.fecha) < mes).reduce((s, m) => s + (m.tipo === 'e' ? m.monto : -m.monto), 0)
  const delMes = movs.filter(m => mesDe(m.fecha) === mes)
  let corr = inicial
  const extracto = delMes.map(m => { corr += m.tipo === 'e' ? m.monto : -m.monto; return { ...m, saldo: corr } })
  const entMes = delMes.filter(m => m.tipo === 'e').reduce((s, m) => s + m.monto, 0)
  const gasMes = delMes.filter(m => m.tipo === 'g').reduce((s, m) => s + m.monto, 0)
  const porConcepto = [...delMes.filter(m => m.tipo === 'g').reduce((x, m) => x.set(m.texto, (x.get(m.texto) || 0) + m.monto), new Map<string, number>())].sort((a, b) => b[1] - a[1])
  const meses = [...new Set([mesDe(ymd()), ...movs.map(m => mesDe(m.fecha))])].sort().reverse()

  async function borrar(m: Mov) {
    if (!window.confirm(`¿Eliminar ${m.tipo === 'e' ? 'la entrada' : 'el gasto'} de ${fmt(m.monto)} (${m.texto})?`)) return
    const { error } = await sb.from(m.tipo === 'e' ? 'caja_entradas' : 'caja_menor').delete().eq('id', m.id)
    if (error) return app.toast(msgError(error), 'error')
    app.toast('Eliminado'); setRec(x => x + 1)
  }
  const puedeBorrar = (m: Mov) => admin || (m.tipo === 'g' && m.por === app.yo?.id && ymd(new Date(m.created_at)) === ymd())
  function csv() {
    descargarCSV(`Caja menor ${mes}.csv`, [['Fecha', 'Tipo', 'Concepto / origen', 'Detalle', 'Entrada', 'Salida', 'Saldo', 'Registrado por', 'Registrado el'],
      ['', '', 'Saldo inicial', '', '', '', inicial, '', ''],
      ...extracto.map(m => [m.fecha, m.tipo === 'e' ? 'Entrada' : 'Gasto', m.texto, m.detalle, m.tipo === 'e' ? m.monto : '', m.tipo === 'g' ? m.monto : '', m.saldo, app.nombre(m.por), `${fdate(m.created_at)} ${fhora(m.created_at)}`]),
      ['', '', 'Totales del mes', '', entMes, gasMes, corr, '', '']])
  }

  return <div className="admin">
    <header className="abar">
      <div className="brand"><img src="icon.svg" alt="" width={32} height={32} /><div><Modulos actual="caj" onCambio={onModulo} /><small>{admin ? 'Administración · ' : ''}{app.yo?.nombre}</small></div></div>
      <div className="abar-r"><button className="btn sm" onClick={() => sb.auth.signOut()}>Salir</button></div>
    </header>
    <main className="apane">
      {!gastos ? <Cargando /> : <>
        <div className={'saldo-caja' + (bajo ? ' bajo' : saldo < 0 ? ' neg' : '')}>
          <small>Dinero disponible en caja menor</small><b>{fmt(saldo)}</b>
          {bajo && <span>⚠ Por debajo del mínimo de {fmt(minimo)}: hay que reponer la caja.</span>}
          {saldo < 0 && <span>⚠ Saldo negativo: hay gastos sin entrada registrada.</span>}
        </div>
        <div className="grid2 cajag mt">
          <section className="panelc">
            {admin && <div className="seg mb"><button aria-pressed={form === 'g'} onClick={() => setForm('g')}>Registrar gasto</button>
              <button aria-pressed={form === 'e'} onClick={() => setForm('e')}>Registrar entrada</button></div>}
            {form === 'g' || !admin ? <FormGasto saldo={saldo} onListo={(f) => { setMes(mesDe(f)); setRec(x => x + 1) }} />
              : <FormEntrada onListo={(f) => { setMes(mesDe(f)); setRec(x => x + 1) }} />}
          </section>
          <section>
            <div className="tool">
              <select className="inp sm" value={mes} onChange={e => setMes(e.target.value)} aria-label="Mes">{meses.map(m => <option key={m} value={m}>{nomMes(m)}</option>)}</select>
              <button className="btn sm" onClick={csv}>Descargar extracto (CSV)</button>
            </div>
            <div className="kpis k3">
              <div><small>Saldo al iniciar el mes</small><b>{fmt(inicial)}</b></div>
              <div><small>Entradas del mes</small><b className="okc">+{fmt(entMes)}</b></div>
              <div><small>Gastos del mes</small><b className="badc">−{fmt(gasMes)}</b></div>
            </div>
            {porConcepto.length > 0 && <><h3 className="t0">Gastos por concepto</h3><div className="bars">{porConcepto.map(([k, v]) => <div className="br" key={k}><span>{k}</span>
              <div className="tr"><i style={{ width: `${(v / porConcepto[0][1]) * 100}%` }} /></div><span className="n">{fmt(v)}</span></div>)}</div></>}
            {admin && <Minimo actual={minimo} />}
          </section>
        </div>
        <h3>Movimientos de {nomMes(mes)}</h3>
        {!extracto.length ? <Vacio>No hay movimientos en este mes.</Vacio> :
          <table className="stack"><thead><tr><th>Fecha</th><th>Movimiento</th><th className="n">Entrada</th><th className="n">Salida</th><th className="n">Saldo</th><th>Soporte</th><th>Registró</th><th></th></tr></thead>
            <tbody>{[...extracto].reverse().map(m => <tr key={m.tipo + m.id}>
              <td>{fdate(m.fecha)}</td>
              <td>{m.tipo === 'e' ? <Tag k="ok">Entrada</Tag> : null} <b>{m.texto}</b>{m.detalle && <div className="note">{m.detalle}</div>}</td>
              <td className="n okc">{m.tipo === 'e' ? fmt(m.monto) : ''}</td><td className="n badc">{m.tipo === 'g' ? fmt(m.monto) : ''}</td>
              <td className="n"><b>{fmt(m.saldo)}</b></td>
              <td>{m.soporte ? <Soporte size="s" path={m.soporte} label="Soporte" /> : <span className="note">—</span>}</td>
              <td className="note">{app.nombre(m.por)}<br />{fdate(m.created_at)} {fhora(m.created_at)}</td>
              <td>{puedeBorrar(m) && <button className="btn sm bad" onClick={() => borrar(m)}>Eliminar</button>}</td>
            </tr>)}</tbody></table>}
        {!admin && <p className="note">Puedes eliminar un gasto que registraste solo el mismo día; después, pídeselo al administrador de caja menor.</p>}
      </>}
    </main>
  </div>
}

function FormGasto({ saldo, onListo }: { saldo: number; onListo: (fecha: string) => void }) {
  const app = useApp()
  const admin = app.acc.caj === 'admin'
  const [f, setF] = useState({ fecha: ymd(), concepto: '', descripcion: '', monto: '', entregado: '' })
  const [sop, setSop] = useState<File | null>(null)
  const [nuevoC, setNuevoC] = useState('')
  const [err, setErr] = useState(''); const [busy, setBusy] = useState(false)
  const cs = app.conceptos.filter(k => k.en_caja && k.activo)
  const sugeridos = [...new Set(app.perfiles.filter(p => p.activo).map(p => p.nombre))].sort()

  async function crearConcepto() {
    const nombre = nuevoC.trim()
    if (nombre.length < 2) return setErr('Escribe el nombre del concepto nuevo.')
    const id = 'caja-' + nombre.toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '')
    const { error } = await sb.from('conceptos').insert({ id, nombre, unidad: 'por gasto', en_viaticos: false, en_caja: true, orden: 80, rut_modo: 'no' })
    if (error) return setErr(msgError(error))
    await app.recargar(['conceptos']); setF({ ...f, concepto: id }); setNuevoC(''); setErr(''); app.toast(`Concepto «${nombre}» creado`)
  }
  async function guardar() {
    setErr('')
    const monto = num(f.monto)
    if (!f.concepto) return setErr('Elige el concepto.')
    if (!monto) return setErr('Escribe el monto gastado.')
    if (f.entregado.trim().length < 2) return setErr('Escribe a quién se entregó o pagó el dinero.')
    if (f.fecha > ymd()) return setErr('La fecha no puede ser futura.')
    if (monto > saldo && !window.confirm(`El gasto (${fmt(monto)}) supera el saldo disponible (${fmt(saldo)}). ¿Registrarlo de todas formas?`)) return
    setBusy(true)
    try {
      const soporte_path = sop ? await subirSoporte(app.yo!.id, sop, 'caj') : null
      const { error } = await sb.from('caja_menor').insert({ fecha: f.fecha, concepto_id: f.concepto, descripcion: f.descripcion.trim() || null,
        monto, entregado_a: f.entregado.trim(), soporte_path, creado_por: app.yo!.id })
      if (error) throw error
      app.toast(`Gasto registrado: ${fmt(monto)}`)
      setF({ fecha: f.fecha, concepto: '', descripcion: '', monto: '', entregado: '' }); setSop(null); onListo(f.fecha)
    } catch (e) { setErr(msgError(e)) } finally { setBusy(false) }
  }
  return <>
    <h3 className="t0">Registrar gasto</h3>
    <div className="grid2">
      <div><label className="f" htmlFor="cm-f">Fecha</label><input id="cm-f" type="date" className="inp" max={ymd()} value={f.fecha} onChange={e => setF({ ...f, fecha: e.target.value })} /></div>
      <div><label className="f" htmlFor="cm-m">Monto</label>
        <div className="money"><span>$</span><input id="cm-m" inputMode="numeric" value={miles(num(f.monto))} onChange={e => setF({ ...f, monto: e.target.value })} placeholder="0" /></div></div>
    </div>
    <label className="f" htmlFor="cm-c">Concepto</label>
    <select id="cm-c" className="inp" value={f.concepto} onChange={e => setF({ ...f, concepto: e.target.value })}>
      <option value="">Selecciona…</option>
      {cs.some(k => !k.en_viaticos) && <optgroup label="Caja menor">{cs.filter(k => !k.en_viaticos).map(k => <option key={k.id} value={k.id}>{k.nombre}</option>)}</optgroup>}
      <optgroup label="Conceptos de viáticos">{cs.filter(k => k.en_viaticos).map(k => <option key={k.id} value={k.id}>{k.nombre}</option>)}</optgroup>
    </select>
    {admin && <div className="range mt8"><input className="inp sm" value={nuevoC} onChange={e => setNuevoC(e.target.value)} placeholder="¿No está? Ej. Fletes, Papelería, Aseo" aria-label="Concepto nuevo" />
      <button className="btn sm" onClick={crearConcepto}>Crear concepto</button></div>}
    <label className="f" htmlFor="cm-e">Entregado / pagado a</label>
    <input id="cm-e" className="inp" list="cm-pers" value={f.entregado} onChange={e => setF({ ...f, entregado: e.target.value })} placeholder="Ej. Servientrega, Mensajero, Juan Pérez" />
    <datalist id="cm-pers">{sugeridos.map(n => <option key={n} value={n} />)}</datalist>
    <label className="f" htmlFor="cm-d">Descripción (opcional)</label>
    <input id="cm-d" className="inp" value={f.descripcion} onChange={e => setF({ ...f, descripcion: e.target.value })} placeholder="Ej. Envío de equipos a cliente en Cali, guía 123456" />
    <label className="f">Soporte (opcional)</label>
    {sop ? <Archivo file={sop} onClear={() => setSop(null)} /> : <Subir label="Adjuntar recibo o foto" onFile={setSop} />}
    <p className="err">{err}</p>
    <button className="big" disabled={busy} onClick={guardar}>{busy ? 'Guardando…' : 'Registrar gasto'}</button>
  </>
}

function FormEntrada({ onListo }: { onListo: (fecha: string) => void }) {
  const app = useApp()
  const [f, setF] = useState({ fecha: ymd(), monto: '', origen: '', nota: '' })
  const [sop, setSop] = useState<File | null>(null)
  const [err, setErr] = useState(''); const [busy, setBusy] = useState(false)
  async function guardar() {
    setErr('')
    if (!num(f.monto)) return setErr('Escribe el monto que entra a la caja.')
    if (f.origen.trim().length < 2) return setErr('Escribe de dónde viene el dinero.')
    setBusy(true)
    try {
      const soporte_path = sop ? await subirSoporte(app.yo!.id, sop, 'caj') : null
      const { error } = await sb.from('caja_entradas').insert({ fecha: f.fecha, monto: num(f.monto), origen: f.origen.trim(), nota: f.nota.trim() || null, soporte_path })
      if (error) throw error
      app.toast(`Entrada registrada: ${fmt(num(f.monto))}`)
      setF({ fecha: f.fecha, monto: '', origen: '', nota: '' }); setSop(null); onListo(f.fecha)
    } catch (e) { setErr(msgError(e)) } finally { setBusy(false) }
  }
  return <>
    <h3 className="t0">Registrar entrada de dinero</h3>
    <div className="grid2">
      <div><label className="f" htmlFor="ce-f">Fecha</label><input id="ce-f" type="date" className="inp" max={ymd()} value={f.fecha} onChange={e => setF({ ...f, fecha: e.target.value })} /></div>
      <div><label className="f" htmlFor="ce-m">Monto</label>
        <div className="money"><span>$</span><input id="ce-m" inputMode="numeric" value={miles(num(f.monto))} onChange={e => setF({ ...f, monto: e.target.value })} placeholder="0" /></div></div>
    </div>
    <label className="f" htmlFor="ce-o">Origen</label>
    <input id="ce-o" className="inp" list="ce-orig" value={f.origen} onChange={e => setF({ ...f, origen: e.target.value })} placeholder="Ej. Reposición de caja, Retiro del banco" />
    <datalist id="ce-orig"><option value="Reposición de caja" /><option value="Retiro del banco" /><option value="Fondo inicial" /><option value="Devolución" /></datalist>
    <label className="f" htmlFor="ce-n">Nota (opcional)</label>
    <input id="ce-n" className="inp" value={f.nota} onChange={e => setF({ ...f, nota: e.target.value })} placeholder="Ej. Cheque 1234, entregado por gerencia" />
    <label className="f">Soporte (opcional)</label>
    {sop ? <Archivo file={sop} onClear={() => setSop(null)} /> : <Subir label="Adjuntar comprobante" onFile={setSop} />}
    <p className="err">{err}</p>
    <button className="big" disabled={busy} onClick={guardar}>{busy ? 'Guardando…' : 'Registrar entrada'}</button>
  </>
}

function Minimo({ actual }: { actual: number }) {
  const app = useApp()
  const [v, setV] = useState(actual ? miles(actual) : '')
  async function ok() {
    const { error } = await sb.rpc('fijar_minimo_caja', { p_valor: num(v) })
    if (error) return app.toast(msgError(error), 'error')
    await app.recargar(['config']); app.toast(num(v) ? `Alerta cuando el saldo baje de ${fmt(num(v))}` : 'Alerta de saldo mínimo desactivada')
  }
  return <div className="minc"><label className="f" htmlFor="cm-min">Avisar cuando el saldo baje de</label>
    <div className="range"><div className="money sm"><span>$</span><input id="cm-min" inputMode="numeric" value={v} onChange={e => setV(miles(num(e.target.value)))} placeholder="0 = sin alerta" /></div>
      <button className="btn sm" onClick={ok}>Guardar</button></div></div>
}
