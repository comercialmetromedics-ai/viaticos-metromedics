import { useCallback, useEffect, useState } from 'react'
import { useApp } from '../lib/store'
import { msgError, sb } from '../lib/sb'
import type { CuentaCobro, Reporte } from '../lib/types'
import { codigo, descargarCSV, fdate, fhora, fmt, ymd } from '../lib/util'
import { Cargando, Modulos, Soporte, Tag, Vacio } from '../ui'
import type { Modulo } from '../ui'

type Tab = 'via' | 'cob' | 'hechos'
const nomMes = (m: string) => new Date(m + '-15T12:00:00-05:00').toLocaleDateString('es-CO', { month: 'long', year: 'numeric' })

/** Módulo de facturación: documento soporte por cada gasto aprobado y cuentas de cobro en Siigo */
export default function FacApp({ onModulo }: { onModulo?: (m: Modulo | null) => void }) {
  const app = useApp()
  const [tab, setTab] = useState<Tab>('via')
  const [reps, setReps] = useState<Reporte[] | null>(null)
  const [ccs, setCcs] = useState<CuentaCobro[] | null>(null)
  const [hechosR, setHechosR] = useState<Reporte[]>([])
  const [hechosC, setHechosC] = useState<CuentaCobro[]>([])
  const [mes, setMes] = useState(ymd().slice(0, 7))

  const cargar = useCallback(async () => {
    const ini = mes + '-01T00:00:00-05:00'
    const fin = new Date(new Date(mes + '-15T12:00:00-05:00').setMonth(new Date(mes + '-15T12:00:00-05:00').getMonth() + 1)).toISOString().slice(0, 7) + '-01T00:00:00-05:00'
    const [a, b, c, d] = await Promise.all([
      sb.from('reportes').select('*').in('estado', ['aprobado', 'parcial']).is('doc_soporte_num', null).order('revisado_at').limit(2000),
      sb.from('cuentas_cobro').select('*').is('generada_at', null).eq('anulada', false).order('created_at').limit(2000),
      sb.from('reportes').select('*').not('doc_soporte_num', 'is', null).gte('doc_soporte_at', ini).lt('doc_soporte_at', fin).order('doc_soporte_at', { ascending: false }),
      sb.from('cuentas_cobro').select('*').not('generada_at', 'is', null).gte('generada_at', ini).lt('generada_at', fin).order('generada_at', { ascending: false })
    ])
    setReps(a.data || []); setCcs(b.data || []); setHechosR(c.data || []); setHechosC(d.data || [])
  }, [mes])
  useEffect(() => { cargar() }, [cargar])
  useEffect(() => {
    const ch = sb.channel('fac').on('postgres_changes', { event: '*', schema: 'public', table: 'reportes' }, () => cargar())
      .on('postgres_changes', { event: '*', schema: 'public', table: 'cuentas_cobro' }, () => cargar()).subscribe()
    return () => { sb.removeChannel(ch) }
  }, [cargar])

  const meses = Array.from({ length: 12 }, (_, i) => { const d = new Date(ymd().slice(0, 7) + '-15T12:00:00-05:00'); d.setMonth(d.getMonth() - i); return d.toISOString().slice(0, 7) })

  function csvHechos() {
    descargarCSV(`Facturación realizada ${mes}.csv`, [['Tipo', 'Código', 'Técnico / Beneficiario', 'Documento', 'Concepto', 'Valor', 'Comprobante Siigo', 'Realizado el', 'Realizado por'],
      ...hechosR.map(r => ['Documento soporte viático', codigo(r.id), app.nombre(r.tecnico), '', app.concepto(r.concepto_id)?.nombre || r.concepto_id, r.aprobado,
        r.doc_soporte_num, `${fdate(r.doc_soporte_at!)} ${fhora(r.doc_soporte_at!)}`, app.nombre(r.doc_soporte_por)]),
      ...hechosC.map(c => ['Cuenta de cobro', 'CC-' + c.id, c.beneficiario, c.documento || '', c.concepto, c.valor, c.siigo_numero, `${fdate(c.generada_at!)} ${fhora(c.generada_at!)}`, app.nombre(c.generada_por)]),
      ['', '', '', '', 'TOTAL', hechosR.reduce((s, r) => s + (r.aprobado || 0), 0) + hechosC.reduce((s, c) => s + c.valor, 0), '', '', '']])
  }

  return <div className="admin">
    <header className="abar">
      <div className="brand"><img src="icon.svg" alt="" width={32} height={32} /><div><Modulos actual="fac" onCambio={onModulo} /><small>{app.yo?.nombre}</small></div></div>
      <div className="abar-r"><button className="btn sm" onClick={() => sb.auth.signOut()}>Salir</button></div>
    </header>
    <nav className="tabs">
      <button aria-current={tab === 'via'} className={reps?.length ? 'hot' : ''} onClick={() => setTab('via')}>Viáticos · documento soporte{!!reps?.length && <em>{reps.length}</em>}</button>
      <button aria-current={tab === 'cob'} className={ccs?.length ? 'hot' : ''} onClick={() => setTab('cob')}>Cuentas de cobro{!!ccs?.length && <em>{ccs.length}</em>}</button>
      <button aria-current={tab === 'hechos'} onClick={() => setTab('hechos')}>Realizados</button>
    </nav>
    <main className="apane">
      {tab === 'via' && (!reps ? <Cargando /> : <>
        <p className="note top">Cada gasto aprobado es un documento soporte en Siigo. Revisa el soporte, créalo en Siigo y escribe aquí el número del comprobante: el gasto pasa a <b>Realizados</b>.</p>
        {!reps.length ? <Vacio>No hay viáticos pendientes de documento soporte. 🎉</Vacio> : reps.map(r => <ItemViatico key={r.id} r={r} onListo={cargar} />)}
      </>)}
      {tab === 'cob' && (!ccs ? <Cargando /> : <>
        <p className="note top">Cuentas de cobro registradas por el administrador. Genérala en Siigo con la información y el desprendible, y escribe el número del comprobante: queda archivada en <b>Realizados</b>.</p>
        {!ccs.length ? <Vacio>No hay cuentas de cobro pendientes. 🎉</Vacio> : ccs.map(c => <ItemCuenta key={c.id} c={c} onListo={cargar} />)}
      </>)}
      {tab === 'hechos' && <>
        <div className="tool">
          <select className="inp sm" value={mes} onChange={e => setMes(e.target.value)} aria-label="Mes">{meses.map(m => <option key={m} value={m}>{nomMes(m)}</option>)}</select>
          <button className="btn sm" onClick={csvHechos} disabled={!hechosR.length && !hechosC.length}>Descargar CSV</button>
        </div>
        <div className="kpis">
          <div className="main"><small>Documentos soporte · {nomMes(mes)}</small><b>{hechosR.length} · {fmt(hechosR.reduce((s, r) => s + (r.aprobado || 0), 0))}</b></div>
          <div><small>Cuentas de cobro generadas</small><b>{hechosC.length} · {fmt(hechosC.reduce((s, c) => s + c.valor, 0))}</b></div>
        </div>
        <h3>Documentos soporte de viáticos</h3>
        {!hechosR.length ? <Vacio>Ninguno en este mes.</Vacio> :
          <table className="stack"><thead><tr><th>Comprobante Siigo</th><th>Gasto</th><th>Técnico</th><th className="n">Valor</th><th>Realizado</th><th></th></tr></thead>
            <tbody>{hechosR.map(r => <tr key={r.id}><td><b>{r.doc_soporte_num}</b></td>
              <td>{codigo(r.id)} · {app.concepto(r.concepto_id)?.nombre}<div className="note">{r.orden} · gasto del {fdate(r.fecha_gasto)}</div></td>
              <td>{app.nombre(r.tecnico)}</td><td className="n">{fmt(r.aprobado || 0)}</td>
              <td className="note">{fdate(r.doc_soporte_at!)} {fhora(r.doc_soporte_at!)}<br />{app.nombre(r.doc_soporte_por)}</td>
              <td><Corregir onGuardar={n => sb.rpc('registrar_doc_soporte', { p_id: r.id, p_numero: n })} actual={r.doc_soporte_num!} onListo={cargar} /></td></tr>)}</tbody></table>}
        <h3>Cuentas de cobro generadas</h3>
        {!hechosC.length ? <Vacio>Ninguna en este mes.</Vacio> :
          <table className="stack"><thead><tr><th>Comprobante Siigo</th><th>Beneficiario</th><th>Concepto</th><th className="n">Valor</th><th>Realizado</th><th></th></tr></thead>
            <tbody>{hechosC.map(c => <tr key={c.id}><td><b>{c.siigo_numero}</b></td>
              <td>{c.beneficiario}{c.documento && <div className="note">{c.documento}</div>}</td><td>{c.concepto}</td><td className="n">{fmt(c.valor)}</td>
              <td className="note">{fdate(c.generada_at!)} {fhora(c.generada_at!)}<br />{app.nombre(c.generada_por)}</td>
              <td><Corregir onGuardar={n => sb.rpc('generar_cuenta_cobro', { p_id: c.id, p_numero: n })} actual={c.siigo_numero!} onListo={cargar} /></td></tr>)}</tbody></table>}
      </>}
    </main>
  </div>
}

function NumeroSiigo({ onGuardar, boton }: { onGuardar: (n: string) => Promise<{ error: unknown }>; boton: string }) {
  const { toast } = useApp()
  const [n, setN] = useState(''); const [err, setErr] = useState(''); const [busy, setBusy] = useState(false)
  async function ok() {
    if (!n.trim()) return setErr('Escribe el número del comprobante de Siigo.')
    setBusy(true); setErr('')
    const { error } = await onGuardar(n.trim())
    setBusy(false)
    if (error) return setErr(msgError(error))
    toast(`Registrado con comprobante ${n.trim()}`)
  }
  return <div className="siigo">
    <input className="inp" value={n} onChange={e => setN(e.target.value)} placeholder="N° comprobante Siigo" aria-label="Número de comprobante Siigo" onKeyDown={e => e.key === 'Enter' && ok()} />
    <button className="btn pri" disabled={busy} onClick={ok}>{busy ? 'Guardando…' : boton}</button>
    {err && <p className="err">{err}</p>}
  </div>
}

function Corregir({ actual, onGuardar, onListo }: { actual: string; onGuardar: (n: string) => PromiseLike<{ error: unknown }>; onListo: () => void }) {
  const { toast } = useApp()
  async function ok() {
    const n = window.prompt('Corregir número de comprobante Siigo', actual)
    if (!n || n.trim() === actual) return
    const { error } = await onGuardar(n.trim())
    if (error) return toast(msgError(error), 'error')
    toast('Número corregido'); onListo()
  }
  return <button className="btn sm" onClick={ok}>Corregir</button>
}

function ItemViatico({ r, onListo }: { r: Reporte; onListo: () => void }) {
  const app = useApp()
  const k = app.concepto(r.concepto_id), o = app.orden(r.orden)
  return <article className="rc fac">
    <div className="thumbs">
      <Soporte path={r.soporte_path} label={r.factura_electronica ? 'Factura' : 'Comprobante'} />
      {r.rut_path && <Soporte path={r.rut_path} label="RUT" />}
      {r.anexo_path && <Soporte path={r.anexo_path} label={k?.anexo_nombre || 'Anexo'} />}
    </div>
    <div className="body">
      <div className="rtop"><b>{k?.nombre}{r.subtipo ? ` · ${r.subtipo}` : ''}</b><b className="amt">{fmt(r.aprobado || 0)}</b></div>
      <div className="meta"><b className="ink">{app.nombre(r.tecnico)}</b> · {r.orden} · {o?.cliente} · {app.ciudad(o?.ciudad_id)}</div>
      <div className="meta">Gasto del {fdate(r.fecha_gasto)} · aprobado {fdate(r.revisado_at!)} {fhora(r.revisado_at!)} por {app.nombre(r.revisado_por)} · {codigo(r.id)}</div>
      <div className="chips2">
        <Tag k={r.factura_electronica ? 'ok' : 'w'}>{r.factura_electronica ? 'Factura electrónica' : 'Soporte no electrónico'}</Tag>
        {r.estado === 'parcial' && <Tag k="w">Aprobado parcial: reportó {fmt(r.monto)}</Tag>}
        {r.retencion && <Tag k="ok">Retención {fmt(r.retencion_valor || 0)}</Tag>}
        {r.retencion === false && <Tag k="w">Sin retención: {r.retencion_nota}</Tag>}
        {r.hospedaje_desde && <Tag k="i">Hospedaje {fdate(r.hospedaje_desde)} → {fdate(r.hospedaje_hasta!)} · {r.noches} noche{r.noches > 1 ? 's' : ''}</Tag>}
        {r.rut_pendiente && <Tag k="w">RUT pendiente</Tag>}
      </div>
      {r.descripcion && <div className="meta">Descripción: {r.descripcion}</div>}
      {r.observaciones && <div className="meta">Nota del técnico: {r.observaciones}</div>}
      <NumeroSiigo boton="Registrar documento soporte" onGuardar={async n => { const x = await sb.rpc('registrar_doc_soporte', { p_id: r.id, p_numero: n }); if (!x.error) onListo(); return x }} />
    </div>
  </article>
}

function ItemCuenta({ c, onListo }: { c: CuentaCobro; onListo: () => void }) {
  const app = useApp()
  return <article className="rc fac">
    <div className="thumbs">{c.soporte_path ? <Soporte path={c.soporte_path} label="Desprendible" /> : <div className="none">Sin<br />desprendible</div>}</div>
    <div className="body">
      <div className="rtop"><b>{c.concepto}</b><b className="amt">{fmt(c.valor)}</b></div>
      <div className="meta"><b className="ink">{c.beneficiario}</b>{c.documento && ` · CC/NIT ${c.documento}`}</div>
      <div className="meta">Fecha {fdate(c.fecha)} · enviada por {app.nombre(c.creado_por)} el {fdate(c.created_at)} {fhora(c.created_at)} · CC-{c.id}</div>
      {c.descripcion && <div className="meta">Detalle: {c.descripcion}</div>}
      <NumeroSiigo boton="Marcar generada" onGuardar={async n => { const x = await sb.rpc('generar_cuenta_cobro', { p_id: c.id, p_numero: n }); if (!x.error) onListo(); return x }} />
    </div>
  </article>
}
