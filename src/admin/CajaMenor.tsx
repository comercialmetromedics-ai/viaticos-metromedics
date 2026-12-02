import { useEffect, useMemo, useState } from 'react'
import { useApp } from '../lib/store'
import { msgError, sb } from '../lib/sb'
import { subirSoporte } from '../lib/img'
import type { CajaMenor as Caja } from '../lib/types'
import { descargarCSV, fdate, fmt, miles, num, ymd } from '../lib/util'
import { Archivo, Cargando, Soporte, Subir, Vacio } from '../ui'

const mesDe = (f: string) => f.slice(0, 7)
const nomMes = (m: string) => new Date(m + '-15T12:00:00-05:00').toLocaleDateString('es-CO', { month: 'long', year: 'numeric' })

/** Gastos de caja menor: concepto, monto y a quién se entrega. Alimenta informes e indicadores. */
export default function CajaMenor({ tick }: { tick: number }) {
  const app = useApp()
  const { conceptos, perfiles, yo, toast, recargar } = app
  const [lista, setLista] = useState<Caja[] | null>(null)
  const [mes, setMes] = useState(mesDe(ymd()))
  const [f, setF] = useState({ fecha: ymd(), concepto: '', descripcion: '', monto: '', entregado: '' })
  const [sop, setSop] = useState<File | null>(null)
  const [nuevoC, setNuevoC] = useState('')
  const [err, setErr] = useState(''); const [busy, setBusy] = useState(false)
  const [rec, setRec] = useState(0)

  useEffect(() => {
    sb.from('caja_menor').select('*').order('fecha', { ascending: false }).order('id', { ascending: false }).limit(5000)
      .then(r => setLista(r.data || []))
  }, [tick, rec])

  const cajaConceptos = conceptos.filter(k => k.en_caja && k.activo)
  const meses = useMemo(() => [...new Set([mesDe(ymd()), ...(lista || []).map(c => mesDe(c.fecha))])].sort().reverse(), [lista])
  const delMes = (lista || []).filter(c => mesDe(c.fecha) === mes)
  const total = delMes.reduce((s, c) => s + c.monto, 0)
  const porConcepto = [...delMes.reduce((m, c) => m.set(c.concepto_id, (m.get(c.concepto_id) || 0) + c.monto), new Map<string, number>())].sort((a, b) => b[1] - a[1])
  const sugeridos = [...new Set([...perfiles.filter(p => p.activo).map(p => p.nombre), ...(lista || []).map(c => c.entregado_a)])].sort()

  async function crearConcepto() {
    const nombre = nuevoC.trim()
    if (nombre.length < 2) return setErr('Escribe el nombre del concepto nuevo.')
    const id = 'caja-' + nombre.toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '')
    const { error } = await sb.from('conceptos').insert({ id, nombre, unidad: 'por gasto', en_viaticos: false, en_caja: true, orden: 80, rut_modo: 'no' })
    if (error) return setErr(msgError(error))
    await recargar(['conceptos']); setF({ ...f, concepto: id }); setNuevoC(''); setErr(''); toast(`Concepto «${nombre}» creado para caja menor`)
  }
  async function guardar() {
    setErr('')
    if (!f.concepto) return setErr('Elige el concepto.')
    if (!num(f.monto)) return setErr('Escribe el monto gastado.')
    if (f.entregado.trim().length < 2) return setErr('Escribe a quién se entregó el dinero.')
    if (f.fecha > ymd()) return setErr('La fecha no puede ser futura.')
    setBusy(true)
    try {
      const soporte_path = sop ? await subirSoporte(yo!.id, sop) : null
      const { error } = await sb.from('caja_menor').insert({ fecha: f.fecha, concepto_id: f.concepto, descripcion: f.descripcion.trim() || null,
        monto: num(f.monto), entregado_a: f.entregado.trim(), soporte_path })
      if (error) throw error
      toast(`Gasto de caja menor registrado: ${fmt(num(f.monto))}`)
      setF({ fecha: f.fecha, concepto: '', descripcion: '', monto: '', entregado: '' }); setSop(null); setMes(mesDe(f.fecha)); setRec(x => x + 1)
    } catch (e) { setErr(msgError(e)) } finally { setBusy(false) }
  }
  async function borrar(c: Caja) {
    if (!window.confirm(`¿Eliminar el gasto de ${fmt(c.monto)} (${app.concepto(c.concepto_id)?.nombre}) entregado a ${c.entregado_a}?`)) return
    const { error } = await sb.from('caja_menor').delete().eq('id', c.id)
    if (error) return toast(msgError(error), 'error')
    toast('Gasto eliminado'); setRec(x => x + 1)
  }
  function csv() {
    descargarCSV(`Caja menor ${mes}.csv`, [['Fecha', 'Concepto', 'Descripción', 'Entregado a', 'Monto', 'Registrado por', 'Registrado el'],
      ...delMes.map(c => [c.fecha, app.concepto(c.concepto_id)?.nombre || c.concepto_id, c.descripcion || '', c.entregado_a, c.monto, app.nombre(c.creado_por), fdate(c.created_at)]),
      ['', '', '', 'TOTAL', total, '', '']])
  }

  return <>
    <div className="grid2 cajag">
      <section className="panelc">
        <h3 className="t0">Registrar gasto de caja menor</h3>
        <div className="grid2">
          <div><label className="f" htmlFor="cm-f">Fecha</label><input id="cm-f" type="date" className="inp" max={ymd()} value={f.fecha} onChange={e => setF({ ...f, fecha: e.target.value })} /></div>
          <div><label className="f" htmlFor="cm-m">Monto gastado</label>
            <div className="money"><span>$</span><input id="cm-m" inputMode="numeric" value={miles(num(f.monto))} onChange={e => setF({ ...f, monto: e.target.value })} placeholder="0" /></div></div>
        </div>
        <label className="f" htmlFor="cm-c">Concepto</label>
        <select id="cm-c" className="inp" value={f.concepto} onChange={e => setF({ ...f, concepto: e.target.value })}>
          <option value="">Selecciona…</option>
          <optgroup label="Conceptos de viáticos">{cajaConceptos.filter(k => k.en_viaticos).map(k => <option key={k.id} value={k.id}>{k.nombre}</option>)}</optgroup>
          {cajaConceptos.some(k => !k.en_viaticos) && <optgroup label="Solo caja menor">{cajaConceptos.filter(k => !k.en_viaticos).map(k => <option key={k.id} value={k.id}>{k.nombre}</option>)}</optgroup>}
        </select>
        <div className="range mt8"><input className="inp sm" value={nuevoC} onChange={e => setNuevoC(e.target.value)} placeholder="¿No está? Ej. Papelería, Aseo, Mensajería" aria-label="Concepto nuevo" />
          <button className="btn sm" onClick={crearConcepto}>Crear concepto</button></div>
        <label className="f" htmlFor="cm-e">Entregado a</label>
        <input id="cm-e" className="inp" list="cm-pers" value={f.entregado} onChange={e => setF({ ...f, entregado: e.target.value })} placeholder="Nombre de quien recibe el dinero" />
        <datalist id="cm-pers">{sugeridos.map(n => <option key={n} value={n} />)}</datalist>
        <label className="f" htmlFor="cm-d">Descripción (opcional)</label>
        <input id="cm-d" className="inp" value={f.descripcion} onChange={e => setF({ ...f, descripcion: e.target.value })} placeholder="Ej. Compra de pilas para termohigrómetros" />
        <label className="f">Soporte (opcional)</label>
        {sop ? <Archivo file={sop} onClear={() => setSop(null)} /> : <Subir label="Adjuntar recibo o foto" onFile={setSop} />}
        <p className="err">{err}</p>
        <button className="big" disabled={busy} onClick={guardar}>{busy ? 'Guardando…' : 'Registrar gasto'}</button>
      </section>
      <section>
        <div className="tool">
          <select className="inp sm" value={mes} onChange={e => setMes(e.target.value)} aria-label="Mes">{meses.map(m => <option key={m} value={m}>{nomMes(m)}</option>)}</select>
          <button className="btn sm" onClick={csv} disabled={!delMes.length}>Descargar CSV</button>
        </div>
        <div className="kpis"><div className="main"><small>Caja menor · {nomMes(mes)}</small><b>{fmt(total)}</b></div><div><small>Gastos</small><b>{delMes.length}</b></div></div>
        {porConcepto.length > 0 && <div className="bars">{porConcepto.map(([k, v]) => <div className="br" key={k}><span>{app.concepto(k)?.nombre || k}</span>
          <div className="tr"><i style={{ width: `${(v / Math.max(...porConcepto.map(x => x[1]))) * 100}%` }} /></div><span className="n">{fmt(v)}</span></div>)}</div>}
      </section>
    </div>
    <h3>Gastos de {nomMes(mes)}</h3>
    {!lista ? <Cargando /> : !delMes.length ? <Vacio>No hay gastos de caja menor en este mes.</Vacio> :
      <table className="stack"><thead><tr><th>Fecha</th><th>Concepto</th><th>Entregado a</th><th className="n">Monto</th><th>Soporte</th><th>Registró</th><th></th></tr></thead>
        <tbody>{delMes.map(c => <tr key={c.id}>
          <td>{fdate(c.fecha)}</td>
          <td><b>{app.concepto(c.concepto_id)?.nombre || c.concepto_id}</b>{c.descripcion && <div className="note">{c.descripcion}</div>}</td>
          <td>{c.entregado_a}</td><td className="n"><b>{fmt(c.monto)}</b></td>
          <td>{c.soporte_path ? <Soporte size="s" path={c.soporte_path} label="Soporte" /> : <span className="note">—</span>}</td>
          <td className="note">{app.nombre(c.creado_por)}<br />{fdate(c.created_at)}</td>
          <td><button className="btn sm bad" onClick={() => borrar(c)}>Eliminar</button></td>
        </tr>)}</tbody></table>}
  </>
}
