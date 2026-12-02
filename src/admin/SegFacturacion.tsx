import { useEffect, useState } from 'react'
import { useApp } from '../lib/store'
import { sb } from '../lib/sb'
import type { CuentaCobro, Reporte } from '../lib/types'
import { codigo, descargarCSV, fdate, fhora, fmt, sumaDias, ymd } from '../lib/util'
import { Cargando, Tag, Vacio } from '../ui'

const dia = (ts: string) => ymd(new Date(ts))
const fdia = (d: string) => new Date(d + 'T12:00:00-05:00').toLocaleDateString('es-CO', { weekday: 'short', day: 'numeric', month: 'short' })

/** El administrador ve cuándo facturación hizo cada documento soporte y cada cuenta de cobro */
export default function SegFacturacion({ tick }: { tick: number }) {
  const app = useApp()
  const [dias, setDias] = useState(30)
  const [reps, setReps] = useState<Reporte[] | null>(null)
  const [ccs, setCcs] = useState<CuentaCobro[]>([])
  const [abierto, setAbierto] = useState<string | null>(null)
  const desde = sumaDias(ymd(), -dias)

  useEffect(() => {
    setReps(null)
    Promise.all([
      sb.from('reportes').select('*').in('estado', ['aprobado', 'parcial']).gte('revisado_at', desde + 'T00:00:00-05:00').order('revisado_at'),
      sb.from('cuentas_cobro').select('*').eq('anulada', false).gte('created_at', desde + 'T00:00:00-05:00').order('created_at')
    ]).then(([a, b]) => { setReps(a.data || []); setCcs(b.data || []) })
  }, [desde, tick])

  if (!reps) return <Cargando />
  const lista = reps
  const pendR = reps.filter(r => !r.doc_soporte_num), pendC = ccs.filter(c => !c.generada_at)
  const porDia = new Map<string, Reporte[]>()
  reps.forEach(r => { const d = dia(r.revisado_at!); porDia.set(d, [...(porDia.get(d) || []), r]) })
  const filasDia = [...porDia.entries()].sort((a, b) => b[0].localeCompare(a[0]))
  const horas = (a: string, b: string) => Math.max(0, (new Date(b).getTime() - new Date(a).getTime()) / 3.6e6)
  const tiempos = reps.filter(r => r.doc_soporte_at).map(r => horas(r.revisado_at!, r.doc_soporte_at!))
  const prom = tiempos.length ? tiempos.reduce((s, x) => s + x, 0) / tiempos.length : null
  const txtT = (h: number) => (h < 24 ? `${Math.round(h)} h` : `${Math.round(h / 24 * 10) / 10} días`)

  function csv() {
    descargarCSV(`Seguimiento facturación desde ${desde}.csv`, [['Tipo', 'Código', 'Técnico / Beneficiario', 'Concepto', 'Valor', 'Aprobado / enviado', 'Comprobante Siigo', 'Realizado el', 'Realizado por'],
      ...lista.map(r => ['Viático', codigo(r.id), app.nombre(r.tecnico), app.concepto(r.concepto_id)?.nombre || r.concepto_id, r.aprobado,
        `${fdate(r.revisado_at!)} ${fhora(r.revisado_at!)}`, r.doc_soporte_num || 'PENDIENTE', r.doc_soporte_at ? `${fdate(r.doc_soporte_at)} ${fhora(r.doc_soporte_at)}` : '', app.nombre(r.doc_soporte_por)]),
      ...ccs.map(c => ['Cuenta de cobro', 'CC-' + c.id, c.beneficiario, c.concepto, c.valor, `${fdate(c.created_at)} ${fhora(c.created_at)}`,
        c.siigo_numero || 'PENDIENTE', c.generada_at ? `${fdate(c.generada_at)} ${fhora(c.generada_at)}` : '', app.nombre(c.generada_por)])])
  }

  return <>
    <div className="tool">
      <span className="note">Lo que facturación ha hecho en Siigo con los viáticos aprobados y las cuentas de cobro.</span>
      <div className="range">
        <select className="inp sm" value={dias} onChange={e => setDias(+e.target.value)} aria-label="Periodo">
          <option value={7}>Últimos 7 días</option><option value={30}>Últimos 30 días</option><option value={90}>Últimos 90 días</option><option value={365}>Último año</option></select>
        <button className="btn sm" onClick={csv}>Descargar CSV</button>
      </div>
    </div>
    <div className="kpis">
      <div className="main"><small>Viáticos sin documento soporte</small><b>{pendR.length} · {fmt(pendR.reduce((s, r) => s + (r.aprobado || 0), 0))}</b></div>
      <div><small>Cuentas de cobro sin generar</small><b>{pendC.length} · {fmt(pendC.reduce((s, c) => s + c.valor, 0))}</b></div>
      <div><small>Documentos soporte hechos</small><b>{reps.length - pendR.length}</b></div>
      <div><small>Tiempo promedio aprobado → documento</small><b>{prom == null ? '—' : txtT(prom)}</b></div>
    </div>

    <h3>Viáticos aprobados por día</h3>
    {!filasDia.length ? <Vacio>No hay viáticos aprobados en el periodo.</Vacio> :
      <table className="stack"><thead><tr><th>Aprobados el</th><th className="n">Gastos</th><th className="n">Valor</th><th>Documento soporte</th><th>Último hecho</th><th></th></tr></thead>
        <tbody>{filasDia.map(([d, rs]) => { const hechos = rs.filter(r => r.doc_soporte_num); const ult = hechos.map(r => r.doc_soporte_at!).sort().pop()
          return [<tr key={d}>
            <td><b>{fdia(d)}</b></td><td className="n">{rs.length}</td><td className="n">{fmt(rs.reduce((s, r) => s + (r.aprobado || 0), 0))}</td>
            <td>{hechos.length === rs.length ? <Tag k="ok">Completo</Tag> : <Tag k="w">{rs.length - hechos.length} pendiente{rs.length - hechos.length > 1 ? 's' : ''}</Tag>} <span className="note">{hechos.length}/{rs.length}</span></td>
            <td>{ult ? `${fdate(ult)} ${fhora(ult)}` : '—'}</td>
            <td><button className="btn sm" onClick={() => setAbierto(abierto === d ? null : d)}>{abierto === d ? 'Ocultar' : 'Ver gastos'}</button></td>
          </tr>,
          abierto === d && <tr key={d + 'x'} className="sub"><td colSpan={6}>
            <table className="mini"><tbody>{rs.map(r => <tr key={r.id}>
              <td>{codigo(r.id)}</td><td>{app.nombre(r.tecnico)}</td><td>{app.concepto(r.concepto_id)?.nombre}{r.subtipo ? ` · ${r.subtipo}` : ''}</td>
              <td className="n">{fmt(r.aprobado || 0)}</td><td>aprobado {fhora(r.revisado_at!)}</td>
              <td>{r.doc_soporte_num ? <>Siigo <b>{r.doc_soporte_num}</b> · {fdate(r.doc_soporte_at!)} {fhora(r.doc_soporte_at!)} · {app.nombre(r.doc_soporte_por)}</> : <span className="warn">Pendiente</span>}</td>
            </tr>)}</tbody></table></td></tr>] })}</tbody></table>}

    <h3>Cuentas de cobro</h3>
    {!ccs.length ? <Vacio>No hay cuentas de cobro en el periodo.</Vacio> :
      <table className="stack"><thead><tr><th>Enviada a facturación</th><th>Beneficiario</th><th>Concepto</th><th className="n">Valor</th><th>Generada en Siigo</th></tr></thead>
        <tbody>{[...ccs].reverse().map(c => <tr key={c.id}>
          <td>{fdate(c.created_at)} {fhora(c.created_at)}</td><td>{c.beneficiario}</td><td>{c.concepto}</td><td className="n">{fmt(c.valor)}</td>
          <td>{c.generada_at ? <>Siigo <b>{c.siigo_numero}</b> · {fdate(c.generada_at)} {fhora(c.generada_at)} · {app.nombre(c.generada_por)}</> : <Tag k="w">Pendiente</Tag>}</td>
        </tr>)}</tbody></table>}
  </>
}
