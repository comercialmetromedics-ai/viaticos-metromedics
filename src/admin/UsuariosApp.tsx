import { useState } from 'react'
import { useApp } from '../lib/store'
import { msgError, sb } from '../lib/sb'
import type { ModAcceso, Nivel, Perfil } from '../lib/types'
import { fdate } from '../lib/util'
import { Modulos, Tag } from '../ui'
import type { Modulo } from '../ui'

const MODS: [ModAcceso, string][] = [['via', 'Viáticos'], ['evi', 'Evidencias'], ['caj', 'Caja menor'], ['fac', 'Facturación']]

/** Administrador general: activa cuentas y asigna el acceso de cada persona a cada módulo */
export default function UsuariosApp({ onModulo }: { onModulo: (m: Modulo | null) => void }) {
  const { perfiles, accesos, yo, toast, recargar } = useApp()
  const [q, setQ] = useState('')
  const nivel = (u: string, m: ModAcceso) => accesos.find(a => a.usuario === u && a.modulo === m)?.nivel || ''

  async function perfil(p: Perfil, c: Partial<Perfil>) {
    if (p.id === yo?.id && (c.rol === 'tecnico' || c.activo === false)) return toast('No puedes quitarte a ti mismo el rol de administrador general.', 'error')
    const { error } = await sb.from('perfiles').update(c).eq('id', p.id)
    if (error) return toast(msgError(error), 'error')
    await recargar(['perfiles']); toast('Usuario actualizado')
  }
  async function acceso(p: Perfil, m: ModAcceso, n: Nivel | '') {
    const { error } = n
      ? await sb.from('accesos').upsert({ usuario: p.id, modulo: m, nivel: n })
      : await sb.from('accesos').delete().eq('usuario', p.id).eq('modulo', m)
    if (error) return toast(msgError(error), 'error')
    await recargar(['accesos']); toast(`${p.nombre.split(' ')[0]}: ${MODS.find(x => x[0] === m)![1]} → ${n === 'admin' ? 'administrador' : n === 'usuario' ? 'usuario' : 'sin acceso'}`)
  }
  async function activar(p: Perfil) {
    await perfil(p, { activo: true })
    if (!accesos.some(a => a.usuario === p.id)) {
      await sb.from('accesos').upsert([{ usuario: p.id, modulo: 'via', nivel: 'usuario' }])
      await recargar(['accesos'])
    }
  }

  const k = q.trim().toLowerCase()
  const lista = [...perfiles].filter(p => !k || (p.nombre + ' ' + (p.email || '')).toLowerCase().includes(k))
    .sort((a, b) => Number(a.activo) - Number(b.activo) || a.nombre.localeCompare(b.nombre))
  const pend = perfiles.filter(p => !p.activo).length

  return <div className="admin">
    <header className="abar">
      <div className="brand"><img src="icon.svg" alt="" width={32} height={32} /><div><Modulos actual="usu" onCambio={onModulo} /><small>Administrador general · {yo?.nombre}</small></div></div>
      <div className="abar-r"><button className="btn sm" onClick={() => sb.auth.signOut()}>Salir</button></div>
    </header>
    <main className="apane">
      <h2>Usuarios y accesos{pend > 0 && <> <Tag k="w">{pend} pendiente{pend > 1 ? 's' : ''}</Tag></>}</h2>
      <p className="note">Cada persona crea su cuenta desde la app con «Crear cuenta» y aparece aquí como <b>pendiente</b>. Actívala y elige a qué módulos entra:
        <b> Usuario</b> usa el módulo (técnico que reporta, carga evidencias o factura) y <b>Administrador</b> además gestiona (aprueba viáticos y cuentas de cobro, registra entradas de caja, gestiona inventarios…).
        El <b>administrador general</b> entra a todo y es quien asigna estos accesos.</p>
      <input className="inp" style={{ maxWidth: 340 }} value={q} onChange={e => setQ(e.target.value)} placeholder="Buscar persona" aria-label="Buscar persona" />
      <div className="tblw mt"><table className="stack">
        <thead><tr><th>Nombre</th><th>Estado</th>{MODS.map(([, l]) => <th key={l}>{l}</th>)}<th>Administrador general</th><th>Registro</th></tr></thead>
        <tbody>{lista.map(p => { const sup = p.rol === 'admin'
          return <tr key={p.id} className={p.activo ? '' : 'pend'}>
            <td><input className="inp sm" defaultValue={p.nombre} aria-label="Nombre" onBlur={e => e.target.value.trim() && e.target.value.trim() !== p.nombre && perfil(p, { nombre: e.target.value.trim() })} />
              <div className="note">{p.email}</div></td>
            <td>{p.activo ? <><Tag k="ok">Activo</Tag> <button className="btn sm" onClick={() => perfil(p, { activo: false })}>Desactivar</button></>
              : <><Tag k="w">Pendiente</Tag> <button className="btn ok sm" onClick={() => activar(p)}>Activar</button></>}</td>
            {MODS.map(([m, l]) => <td key={m}>{sup ? <span className="note">Todo</span>
              : <select className={'inp sm niv ' + (nivel(p.id, m) || 'no')} value={nivel(p.id, m)} aria-label={`${l} de ${p.nombre}`} onChange={e => acceso(p, m, e.target.value as Nivel | '')}>
                <option value="">Sin acceso</option><option value="usuario">Usuario</option><option value="admin">Administrador</option></select>}</td>)}
            <td><label className="ckl"><input type="checkbox" checked={sup} onChange={e => {
              if (e.target.checked && !window.confirm(`¿Hacer a ${p.nombre} administrador general? Podrá entrar a todo y asignar accesos.`)) return
              perfil(p, { rol: e.target.checked ? 'admin' : 'tecnico' })
            }} /> {sup ? 'Sí' : 'No'}</label></td>
            <td>{fdate(p.created_at)}</td>
          </tr> })}</tbody></table></div>
    </main>
  </div>
}
