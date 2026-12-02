import { useEffect, useMemo, useState } from 'react'
import { useApp } from '../lib/store'
import { msgError, sb } from '../lib/sb'
import { subirSoporte } from '../lib/img'
import type { CuentaCobro } from '../lib/types'
import { descargarCSV, fdate, fhora, fmt, miles, num, ymd } from '../lib/util'
import { Archivo, Cargando, Soporte, Subir, Tag, Vacio } from '../ui'

const nomMes = (m: string) => new Date(m + '-15T12:00:00-05:00').toLocaleDateString('es-CO', { month: 'long', year: 'numeric' })

/** El administrador registra la cuenta de cobro con su desprendible; facturación la genera en Siigo */
export default function CuentasCobro({ tick }: { tick: number }) {
  const app = useApp()
  const [lista, setLista] = useState<CuentaCobro[] | null>(null)
  const [ver, setVer] = useState<'pend' | 'gen'>('pend')
  const [mes, setMes] = useState(ymd().slice(0, 7))
  const [f, setF] = useState({ fecha: ymd(), beneficiario: '', documento: '', concepto: '', descripcion: '', valor: '' })
  const [sop, setSop] = useState<File | null>(null)
  const [err, setErr] = useState(''); const [busy, setBusy] = useState(false); const [rec, setRec] = useState(0)

  useEffect(() => {
    sb.from('cuentas_cobro').select('*').order('fecha', { ascending: false }).order('id', { ascending: false }).limit(5000).then(r => setLista(r.data || []))
  }, [tick, rec])

  const conceptosPrev = useMemo(() => [...new Set((lista || []).map(c => c.concepto))].sort(), [lista])
  const terceros = useMemo(() => {
    const m = new Map<string, string>(); (lista || []).forEach(c => { if (!m.has(c.beneficiario)) m.set(c.beneficiario, c.documento || '') }); return m
  }, [lista])
  const pend = (lista || []).filter(c => !c.generada_at && !c.anulada)
  const gen = (lista || []).filter(c => c.generada_at && (c.generada_at.slice(0, 7) === mes || c.fecha.slice(0, 7) === mes))
  const meses = useMemo(() => [...new Set([ymd().slice(0, 7), ...(lista || []).filter(c => c.generada_at).map(c => c.fecha.slice(0, 7))])].sort().reverse(), [lista])

  async function guardar() {
    setErr('')
    if (f.beneficiario.trim().length < 2) return setErr('Escribe el nombre del beneficiario.')
    if (f.concepto.trim().length < 2) return setErr('Escribe el concepto de la cuenta de cobro.')
    if (!num(f.valor)) return setErr('Escribe el valor.')
    setBusy(true)
    try {
      const soporte_path = sop ? await subirSoporte(app.yo!.id, sop) : null
      const { error } = await sb.from('cuentas_cobro').insert({ fecha: f.fecha, beneficiario: f.beneficiario.trim(), documento: f.documento.trim() || null,
        concepto: f.concepto.trim(), descripcion: f.descripcion.trim() || null, valor: num(f.valor), soporte_path })
      if (error) throw error
      app.toast('Cuenta de cobro enviada a facturación')
      setF({ fecha: f.fecha, beneficiario: '', documento: '', concepto: '', descripcion: '', valor: '' }); setSop(null); setVer('pend'); setRec(x => x + 1)
    } catch (e) { setErr(msgError(e)) } finally { setBusy(false) }
  }
  async function borrar(c: CuentaCobro) {
    if (!window.confirm(`¿Eliminar la cuenta de cobro de ${c.beneficiario} por ${fmt(c.valor)}? Aún no se ha generado en Siigo.`)) return
    const { error } = await sb.from('cuentas_cobro').delete().eq('id', c.id)
    if (error) return app.toast(msgError(error), 'error')
    app.toast('Cuenta de cobro eliminada'); setRec(x => x + 1)
  }
  function csv() {
    const filas = ver === 'pend' ? pend : gen
    descargarCSV(`Cuentas de cobro ${ver === 'pend' ? 'pendientes' : mes}.csv`, [['Fecha', 'Beneficiario', 'Documento', 'Concepto', 'Descripción', 'Valor', 'Estado', 'Comprobante Siigo', 'Generada el', 'Generada por', 'Registrada por'],
      ...filas.map(c => [c.fecha, c.beneficiario, c.documento || '', c.concepto, c.descripcion || '', c.valor, c.generada_at ? 'Generada' : 'Pendiente',
        c.siigo_numero || '', c.generada_at ? fdate(c.generada_at) : '', app.nombre(c.generada_por), app.nombre(c.creado_por)]),
      ['', '', '', '', 'TOTAL', filas.reduce((s, c) => s + c.valor, 0), '', '', '', '', '']])
  }
  const filas = ver === 'pend' ? pend : gen

  return <>
    <div className="grid2 cajag">
      <section className="panelc">
        <h3 className="t0">Nueva cuenta de cobro</h3>
        <p className="note">Se envía a facturación, que la genera en Siigo y registra el número de comprobante.</p>
        <div className="grid2">
          <div><label className="f" htmlFor="cc-b">Beneficiario</label>
            <input id="cc-b" className="inp" list="cc-ter" value={f.beneficiario} onChange={e => { const b = e.target.value; setF({ ...f, beneficiario: b, documento: terceros.get(b) ?? f.documento }) }} placeholder="Nombre o razón social" />
            <datalist id="cc-ter">{[...terceros.keys()].map(n => <option key={n} value={n} />)}</datalist></div>
          <div><label className="f" htmlFor="cc-d">Cédula / NIT</label><input id="cc-d" className="inp" value={f.documento} onChange={e => setF({ ...f, documento: e.target.value })} placeholder="Ej. 1020304050" /></div>
          <div><label className="f" htmlFor="cc-f">Fecha</label><input id="cc-f" type="date" className="inp" max={ymd()} value={f.fecha} onChange={e => setF({ ...f, fecha: e.target.value })} /></div>
          <div><label className="f" htmlFor="cc-v">Valor</label>
            <div className="money"><span>$</span><input id="cc-v" inputMode="numeric" value={miles(num(f.valor))} onChange={e => setF({ ...f, valor: e.target.value })} placeholder="0" /></div></div>
        </div>
        <label className="f" htmlFor="cc-c">Concepto</label>
        <input id="cc-c" className="inp" list="cc-con" value={f.concepto} onChange={e => setF({ ...f, concepto: e.target.value })} placeholder="Ej. Servicio de transporte, Apoyo técnico en calibración" />
        <datalist id="cc-con">{conceptosPrev.map(n => <option key={n} value={n} />)}</datalist>
        <label className="f" htmlFor="cc-x">Detalle (opcional)</label>
        <input id="cc-x" className="inp" value={f.descripcion} onChange={e => setF({ ...f, descripcion: e.target.value })} placeholder="Ej. Orden 4120-CAL-MMCS, del 3 al 5 de diciembre" />
        <label className="f">Desprendible / transferencia</label>
        {sop ? <Archivo file={sop} onClear={() => setSop(null)} /> : <Subir label="Adjuntar desprendible (foto o PDF)" onFile={setSop} />}
        <p className="err">{err}</p>
        <button className="big" disabled={busy} onClick={guardar}>{busy ? 'Enviando…' : 'Enviar a facturación'}</button>
      </section>
      <section>
        <div className="kpis">
          <div className="main"><small>Pendientes en facturación</small><b>{pend.length} · {fmt(pend.reduce((s, c) => s + c.valor, 0))}</b></div>
          <div><small>Generadas en {nomMes(mes)}</small><b>{fmt((lista || []).filter(c => c.generada_at?.slice(0, 7) === mes).reduce((s, c) => s + c.valor, 0))}</b></div>
        </div>
        <p className="note">Las generadas quedan archivadas con su número de comprobante de Siigo, para el control de lo reportado a la DIAN.</p>
      </section>
    </div>
    <div className="tool mt">
      <div className="seg"><button aria-pressed={ver === 'pend'} onClick={() => setVer('pend')}>Pendientes ({pend.length})</button>
        <button aria-pressed={ver === 'gen'} onClick={() => setVer('gen')}>Generadas</button></div>
      {ver === 'gen' && <select className="inp sm" value={mes} onChange={e => setMes(e.target.value)} aria-label="Mes">{meses.map(m => <option key={m} value={m}>{nomMes(m)}</option>)}</select>}
      <button className="btn sm" onClick={csv} disabled={!filas.length}>Descargar CSV</button>
    </div>
    {!lista ? <Cargando /> : !filas.length ? <Vacio>{ver === 'pend' ? 'No hay cuentas de cobro pendientes en facturación.' : 'No hay cuentas de cobro generadas en este mes.'}</Vacio> :
      <table className="stack"><thead><tr><th>Fecha</th><th>Beneficiario</th><th>Concepto</th><th className="n">Valor</th><th>Desprendible</th><th>Estado</th><th></th></tr></thead>
        <tbody>{filas.map(c => <tr key={c.id}>
          <td>{fdate(c.fecha)}</td>
          <td><b>{c.beneficiario}</b>{c.documento && <div className="note">{c.documento}</div>}</td>
          <td>{c.concepto}{c.descripcion && <div className="note">{c.descripcion}</div>}</td>
          <td className="n"><b>{fmt(c.valor)}</b></td>
          <td>{c.soporte_path ? <Soporte size="s" path={c.soporte_path} label="Desprendible" /> : <span className="note">—</span>}</td>
          <td>{c.generada_at ? <><Tag k="ok">Generada</Tag><div className="note">Siigo {c.siigo_numero}<br />{fdate(c.generada_at)} {fhora(c.generada_at)} · {app.nombre(c.generada_por)}</div></>
            : <><Tag k="w">En facturación</Tag><div className="note">Enviada {fdate(c.created_at)} {fhora(c.created_at)}</div></>}</td>
          <td>{!c.generada_at && <button className="btn sm bad" onClick={() => borrar(c)}>Eliminar</button>}</td>
        </tr>)}</tbody></table>}
  </>
}
