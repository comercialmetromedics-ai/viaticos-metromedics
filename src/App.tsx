import { useEffect, useState } from 'react'
import { useApp } from './lib/store'
import { configurado, sb } from './lib/sb'
import Login, { NuevaClave } from './Login'
import TecApp from './tec/TecApp'
import AdminApp from './admin/AdminApp'
import EviTec from './evi/EviTec'
import EviAdmin from './evi/EviAdmin'
import FacApp from './fac/FacApp'
import UsuariosApp from './admin/UsuariosApp'
import CajaApp from './admin/CajaMenor'
import type { Modulo } from './ui'

export default function App() {
  const { session, yo, cargando, recargar, acc, superadmin } = useApp()
  const [recuperar, setRecuperar] = useState(false)
  const [modo, setModo] = useState<'admin' | 'tec'>(() => (localStorage.getItem('modo') as 'admin' | 'tec') || 'admin')
  useEffect(() => {
    const { data } = sb.auth.onAuthStateChange(e => { if (e === 'PASSWORD_RECOVERY') setRecuperar(true) })
    return () => data.subscription.unsubscribe()
  }, [])
  const [modulo, setModulo] = useState<Modulo | null>(() => (sessionStorage.getItem('modulo') as Modulo) || null)
  const cambiarMod = (m: Modulo | null) => { try { if (m) sessionStorage.setItem('modulo', m); else sessionStorage.removeItem('modulo') } catch { /* sin almacenamiento */ } setModulo(m) }
  const cambiar = (m: 'admin' | 'tec') => { try { localStorage.setItem('modo', m) } catch { /* sin almacenamiento */ } setModo(m) }

  if (!configurado) return (
    <main className="login"><div className="card"><h1>Falta configurar</h1>
      <p>Crea el archivo <code>.env</code> con <code>VITE_SUPABASE_URL</code> y <code>VITE_SUPABASE_ANON_KEY</code> (ver README).</p></div></main>
  )
  if (recuperar) return <NuevaClave onListo={() => setRecuperar(false)} />
  if (cargando) return <main className="login"><p className="hint">Cargando…</p></main>
  if (!session) return <Login />
  if (!yo || !yo.activo) return (
    <main className="login"><div className="card">
      <h1>Cuenta pendiente</h1>
      <p>Hola{yo ? ' ' + yo.nombre.split(' ')[0] : ''}. Tu cuenta fue creada, pero el administrador todavía debe activarla.</p>
      <p className="hint">Cuando te avise, toca “Ya me activaron”.</p>
      <button className="big" onClick={() => recargar()}>Ya me activaron</button>
      <div className="links"><button onClick={() => sb.auth.signOut()}>Salir</button></div>
    </div></main>
  )
  const mods = (['via', 'evi', 'caj', 'fac'] as const).filter(m => acc[m])
  if (!mods.length && !superadmin) return (
    <main className="login"><div className="card">
      <h1>Sin módulos asignados</h1>
      <p>Hola {yo.nombre.split(' ')[0]}. Tu cuenta está activa, pero todavía no tienes acceso a ningún módulo. Pide al administrador que te lo asigne.</p>
      <button className="big" onClick={() => recargar()}>Volver a intentar</button>
      <div className="links"><button onClick={() => sb.auth.signOut()}>Salir</button></div>
    </div></main>
  )
  // Si solo tiene un módulo entra directo
  const actual: Modulo | null = modulo && (modulo === 'usu' ? superadmin : acc[modulo]) ? modulo : (mods.length === 1 && !superadmin ? mods[0] : null)
  const volver = mods.length > 1 || superadmin ? cambiarMod : undefined
  if (!actual) return <Inicio nombre={yo.nombre} mods={mods} superadmin={superadmin} onElegir={cambiarMod} />
  if (actual === 'usu') return <UsuariosApp onModulo={cambiarMod} />
  if (actual === 'fac') return <FacApp onModulo={volver} />
  if (actual === 'caj') return <CajaApp onModulo={volver} />
  const esAdmin = acc[actual] === 'admin'
  const admin = esAdmin && modo === 'admin'
  const onAdmin = esAdmin ? () => cambiar('admin') : undefined
  if (actual === 'evi') return admin ? <EviAdmin key="ea" onTec={() => cambiar('tec')} onModulo={volver} /> : <EviTec key="et" onAdmin={onAdmin} onModulo={volver} />
  if (admin) return <AdminApp key="va" onTec={() => cambiar('tec')} onModulo={volver} />
  return <TecApp key="vt" onAdmin={onAdmin} onModulo={volver} />
}

const CARDS: Record<'via' | 'evi' | 'fac' | 'caj', [string, string, string]> = {
  via: ['$', 'Viáticos', 'Reportar gastos por orden de servicio, saldos y cuentas de cobro.'],
  caj: ['💵', 'Caja menor', 'Dinero disponible, entradas y gastos de caja (fletes, papelería…).'],
  evi: ['📷', 'Evidencias de calibración', 'Inventario del servicio y fotos del equipo y del sticker.'],
  fac: ['🧾', 'Facturación', 'Documentos soporte de viáticos y cuentas de cobro pendientes en Siigo.']
}

function Inicio({ nombre, mods, superadmin, onElegir }: { nombre: string; mods: ('via' | 'evi' | 'fac' | 'caj')[]; superadmin: boolean; onElegir: (m: Modulo) => void }) {
  return <main className="inicio">
    <div className="ini-c">
      <img src="icon.svg" alt="" width={48} height={48} />
      <p className="hint">Portal Metromedics</p>
      <h1>Hola, {nombre.split(' ')[0]}</h1>
      <p className="hint ink">¿A qué módulo quieres entrar?</p>
      {mods.map(m => <button key={m} className="modcard" onClick={() => onElegir(m)}>
        <span className="ic">{CARDS[m][0]}</span><div><b>{CARDS[m][1]}</b><small>{CARDS[m][2]}</small></div><i>›</i>
      </button>)}
      {superadmin && <button className="modcard alt" onClick={() => onElegir('usu')}>
        <span className="ic">👥</span><div><b>Usuarios y accesos</b><small>Activar cuentas y decidir quién entra a cada módulo.</small></div><i>›</i>
      </button>}
      <div className="links"><button onClick={() => sb.auth.signOut()}>Salir</button></div>
    </div>
  </main>
}
