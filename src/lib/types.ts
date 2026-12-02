export type Rol = 'tecnico' | 'admin'
export interface Perfil { id: string; nombre: string; email: string | null; rol: Rol; activo: boolean; created_at: string }
export interface Ciudad { id: number; nombre: string; orden: number; activo: boolean }
export interface Concepto {
  id: string; nombre: string; unidad: string; subtipos: string[]
  requiere_descripcion: boolean; por_noche: boolean; activo: boolean; orden: number; tope_base: number | null
  rut_modo: Modo; anexo_nombre: string | null; anexo_modo: Modo; pide_retencion: boolean
  retencion_pct: number | null; retencion_base: number | null; en_viaticos: boolean; en_caja: boolean
}
export type Modo = 'obligatorio' | 'opcional' | 'no'
export interface Tope { concepto_id: string; ciudad_id: number; valor: number | null }
export interface Config { id: number; lim_lv: string; lim_sab: string; lim_dom: string; avisos: number[]; politica: 'marcar' | 'bloquear'; zona: string; caja_minimo?: number }
export interface Orden { num: string; cliente: string; ciudad_id: number; creada_por: string | null; responsable: string; created_at: string; archivada: boolean }
export type Estado = 'pendiente' | 'aprobado' | 'parcial' | 'rechazado'
export interface Reporte {
  id: number; orden: string; tecnico: string; fecha_gasto: string; enviado_at: string
  concepto_id: string; subtipo: string | null; descripcion: string | null; noches: number; monto: number
  factura_electronica: boolean; soporte_path: string; rut_path: string | null; anexo_path: string | null; rut_pendiente: boolean; anexo_pendiente: boolean
  retencion: boolean | null; retencion_valor: number | null; retencion_nota: string | null; observaciones: string | null
  estado: Estado; aprobado: number | null; motivo: string | null; reenvios: number; extemporaneo: boolean
  revisado_por: string | null; revisado_at: string | null; legalizacion_id: number | null
  hospedaje_desde: string | null; hospedaje_hasta: string | null
  doc_soporte_num: string | null; doc_soporte_at: string | null; doc_soporte_por: string | null
}
export interface Consignacion { id: number; orden: string; tecnico: string; fecha: string; monto: number; medio: string; nota: string | null; created_at: string; legalizacion_id: number | null }
export interface Traspaso { id: number; orden: string; de: string; a: string; fecha: string; monto: number; nota: string | null; created_at: string; legalizacion_de: number | null; legalizacion_a: number | null }
export interface Saldo {
  orden: string; tecnico: string; consignado: number; traspaso_recibido: number; traspaso_entregado: number
  reportado: number; aprobado: number; por_revisar: number; rechazado: number; es_responsable: boolean
}
export interface Historial { id: number; reporte_id: number; at: string; texto: string }
export interface Legalizacion {
  id: number; orden: string; tecnico: string; consignado: number; traspaso_recibido: number; traspaso_entregado: number
  reportado: number; aprobado: number; no_aprobado: number; resultado: number; n_reportes: number
  desde: string | null; hasta: string | null; fecha: string; medio: string | null; nota: string | null
  comprobante_path: string | null; creado_por: string | null; created_at: string
}

// ---------- Evidencias de calibración ----------
export interface Inventario {
  orden: string; archivo_path: string; nombre_archivo: string | null; hoja: string; fila_encabezado: number
  col_codigos: number[]; col_serie: number | null; col_desc: number[]; ultima_col: number; encabezados: string[]
  cargado_por: string; cargado_at: string
}
export interface Equipo {
  id: number; orden: string; fila: number | null; codigo: string | null; codigos: string[]; serie: string | null; descripcion: string | null
  datos: string[]; agregado_por: string | null; agregado_at: string | null
  foto_equipo: string | null; foto_sticker: string | null; nota: string | null; evidencia_por: string | null; evidencia_at: string | null
}
export interface Avance { orden: string; total: number; con_evidencia: number; agregados: number; ultima: string | null }
export interface Servicio { num: string; cliente: string; ciudad_id: number; responsable: string; created_at: string; archivado: boolean }

// ---------- Portal: accesos, caja menor, cuentas de cobro ----------
export type ModAcceso = 'via' | 'evi' | 'fac' | 'caj'
export type Nivel = 'usuario' | 'admin'
export interface Acceso { usuario: string; modulo: ModAcceso; nivel: Nivel }
export interface CajaMenor { id: number; fecha: string; concepto_id: string; descripcion: string | null; monto: number; entregado_a: string; soporte_path: string | null; creado_por: string; created_at: string }
export interface CuentaCobro {
  id: number; fecha: string; beneficiario: string; documento: string | null; concepto: string; descripcion: string | null; valor: number
  soporte_path: string | null; creado_por: string; created_at: string; siigo_numero: string | null; generada_por: string | null; generada_at: string | null; anulada: boolean
}
export interface CajaEntrada { id: number; fecha: string; monto: number; origen: string; nota: string | null; soporte_path: string | null; creado_por: string; created_at: string }
