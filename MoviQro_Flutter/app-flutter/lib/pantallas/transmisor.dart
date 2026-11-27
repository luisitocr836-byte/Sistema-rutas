import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/entorno.dart';
import '../config/tema.dart';
import '../core/core.dart';
import '../estado/gps_colaborativo_modelo.dart';
import '../estado/transmision_modelo.dart';
import '../servicios/auth_conductor.dart';
import '../servicios/transmisor_gps.dart';
import '../utilidades/formato.dart';
import '../widgets/comunes.dart';

const _intervalosS = [3, 4, 5, 10];

/// Modo conductor: transmisor GPS para unidades autorizadas.
class PantallaTransmisor extends StatefulWidget {
  const PantallaTransmisor({super.key});

  @override
  State<PantallaTransmisor> createState() => _PantallaTransmisorState();
}

class _PantallaTransmisorState extends State<PantallaTransmisor> {
  final _email = TextEditingController();
  final _clave = TextEditingController();
  bool _entrando = false;
  String? _errorAuth;
  final AuthConductor _auth = AuthConductor();
  StreamSubscription<AuthState>? _suscripcionSesion;
  int _generacionAutorizacion = 0;
  ({
    String usuarioId,
    int idConductor,
    int idUnidad,
    String numeroEconomico,
    String nombre,
    String rolGps,
    String? numeroRuta,
  })? _autorizacion;

  SupabaseClient? get _db =>
      Entorno.supabaseConfigurado ? Supabase.instance.client : null;

  @override
  void initState() {
    super.initState();
    final db = _db;
    if (db == null) return;
    _suscripcionSesion = db.auth.onAuthStateChange.listen(_alCambiarSesion);
    final usuarioId = db.auth.currentUser?.id;
    if (usuarioId != null) {
      unawaited(_cargarAutorizacion(usuarioId: usuarioId));
    }
  }

  @override
  void dispose() {
    unawaited(_suscripcionSesion?.cancel());
    _email.dispose();
    _clave.dispose();
    super.dispose();
  }

  void _alCambiarSesion(AuthState estado) {
    final usuarioId = estado.session?.user.id;
    final generacion = ++_generacionAutorizacion;
    if (usuarioId == null) {
      if (mounted) {
        setState(() {
          _autorizacion = null;
          _errorAuth = null;
        });
      }
      return;
    }
    unawaited(
      _cargarAutorizacion(usuarioId: usuarioId, generacion: generacion),
    );
  }

  Future<void> _cargarAutorizacion({
    required String usuarioId,
    int? generacion,
  }) async {
    final db = _db;
    if (db == null || !mounted) return;

    final solicitud = generacion ?? ++_generacionAutorizacion;
    setState(() {
      _errorAuth = null;
      _autorizacion = null;
    });

    try {
      final data = await db.rpc('gps_autorizacion');

      if (!mounted ||
          solicitud != _generacionAutorizacion ||
          db.auth.currentUser?.id != usuarioId) {
        return;
      }

      if (data == null || data is! Map) {
        setState(() {
          _errorAuth = 'Esta cuenta no está autorizada '
              'como conductor de MoviQro.';
        });
        return;
      }

      setState(() {
        _autorizacion = (
          usuarioId: usuarioId,
          idConductor: (data['id_conductor'] as num).toInt(),
          idUnidad: (data['id_unidad'] as num).toInt(),
          numeroEconomico: data['numero_economico'].toString(),
          nombre: data['nombre'].toString(),
          rolGps: data['rol_gps'].toString(),
          numeroRuta: data['numero_ruta']?.toString(),
        );
      });
    } catch (e) {
      if (!mounted ||
          solicitud != _generacionAutorizacion ||
          db.auth.currentUser?.id != usuarioId) {
        return;
      }

      setState(() {
        _autorizacion = null;
        _errorAuth = 'No se pudo verificar la autorización: '
            '${mensajeDeError(e)}';
      });
    }
  }

  Future<void> _iniciarSesion() async {
    final db = _db;
    if (db == null) return;
    final colaboracion = context.read<GpsColaborativoModelo>();
    setState(() {
      _entrando = true;
      _errorAuth = null;
    });
    try {
      await colaboracion.desactivar();
      await _auth.iniciarSesion(
        correo: _email.text,
        contrasena: _clave.text,
      );
      if (!mounted) return;
      _clave.clear();
      final usuarioId = db.auth.currentUser?.id;
      if (usuarioId != null) {
        await _cargarAutorizacion(usuarioId: usuarioId);
      }
    } on AuthException {
      if (mounted) {
        setState(() => _errorAuth = 'Correo o contraseña incorrectos.');
      }
    } catch (e) {
      if (mounted) setState(() => _errorAuth = mensajeDeError(e));
    } finally {
      if (mounted) setState(() => _entrando = false);
    }
  }

  Future<void> _cerrarSesion() async {
    final colaboracion = context.read<GpsColaborativoModelo>();
    Object? error;
    try {
      await context.read<TransmisionModelo>().detener();
    } catch (e) {
      error = e;
    }
    try {
      await colaboracion.desactivar();
    } catch (e) {
      error ??= e;
    }
    try {
      await _auth.cerrarSesion();
    } catch (e) {
      error ??= e;
    }
    if (mounted) {
      setState(() {
        _autorizacion = null;
        _errorAuth = error == null
            ? null
            : 'No se pudo completar el cierre de sesión: $error';
      });
    }
  }

  Future<void> _iniciar() async {
    final transmision = context.read<TransmisionModelo>();
    final db = _db;

    if (transmision.ocupado) return;

    if (db == null) {
      mostrarAviso(
        context,
        'Supabase no está configurado.',
      );
      return;
    }

    if (db.auth.currentSession == null) {
      mostrarAviso(
        context,
        'Inicia sesión como conductor.',
      );
      return;
    }

    final usuarioId = db.auth.currentUser?.id;
    if (usuarioId == null) {
      mostrarAviso(context, 'Inicia sesión como conductor.');
      return;
    }

    await _cargarAutorizacion(usuarioId: usuarioId);

    if (!mounted || transmision.ocupado) return;

    final autorizacion = _autorizacion;
    if (autorizacion == null || autorizacion.usuarioId != usuarioId) {
      mostrarAviso(
        context,
        'No tienes una unidad autorizada.',
      );
      return;
    }

    try {
      await transmision.iniciar(
        idUnidad: autorizacion.idUnidad,
        usuarioId: usuarioId,
      );
    } catch (error) {
      if (mounted) {
        setState(
            () => _errorAuth = 'No se pudo iniciar la transmisión: $error');
      }
    }
  }

  Future<void> _detener() async {
    try {
      await context.read<TransmisionModelo>().detener();
    } catch (error) {
      if (mounted) {
        setState(
            () => _errorAuth = 'No se pudo detener la transmisión: $error');
      }
    }
  }

  String _descripcion(TransmisionModelo transmision) {
    if (_db == null) {
      return 'No existe conexión configurada con Supabase.';
    }

    if (_db!.auth.currentSession == null) {
      return 'Inicia sesión como conductor para transmitir.';
    }

    final auth = _autorizacion;

    if (auth == null) {
      return 'Esta cuenta no tiene autorización activa.';
    }

    return 'Conductor: ${auth.nombre}\n'
        'Unidad: ${auth.numeroEconomico}\n'
        'Ruta: ${auth.numeroRuta ?? "Sin asignar"}\n'
        'GPS: ${auth.rolGps == "principal" ? "Principal" : "Secundario"}\n'
        'Intervalo de transmisión: ${transmision.intervalo.inSeconds} segundos.';
  }

  @override
  Widget build(BuildContext context) {
    final transmision = context.watch<TransmisionModelo>();
    final est = transmision.estadisticas;
    final db = _db;
    final sesion = db?.auth.currentSession;
    final autorizacion =
        _autorizacion?.usuarioId == sesion?.user.id ? _autorizacion : null;
    final l = est.ultimaLectura;

    return PantallaBase(
      titulo: 'Modo conductor',
      conVolver: true,
      hijos: [
        const Text(
            'Transmisor GPS para unidades autorizadas. Captura latitud, longitud, velocidad y precisión, y las envía a la base de datos.',
            style: TextStyle(color: Colores.atenuado, fontSize: 13)),
        const SizedBox(height: 14),
        if (db != null)
          _Panel(titulo: 'Cuenta del conductor', hijos: [
            if (sesion != null) ...[
              Text('Sesión: ${sesion.user.email ?? 'cuenta de la unidad'}'),
              const SizedBox(height: 4),
              Text(
                  autorizacion != null
                      ? 'Unidad autorizada: ${autorizacion.numeroEconomico}'
                      : 'Sin unidad autorizada',
                  style: TextStyle(
                      color: autorizacion != null
                          ? Colores.exito
                          : Colores.alerta)),
              if (autorizacion != null) ...[
                const SizedBox(height: 8),
                Text('Conductor: ${autorizacion.nombre}'),
                Text(
                  'Ruta: ${autorizacion.numeroRuta ?? "Sin asignar"}',
                ),
                Text(
                  'Rol GPS: ${autorizacion.rolGps.toUpperCase()}',
                  style: const TextStyle(
                    color: Colores.exito,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              OutlinedButton(
                  onPressed: _cerrarSesion, child: const Text('Cerrar sesión')),
            ] else ...[
              TextField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: 'Correo')),
              TextField(
                  controller: _clave,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Contraseña')),
              const SizedBox(height: 10),
              FilledButton(
                  onPressed: _entrando ? null : _iniciarSesion,
                  child: Text(_entrando ? 'Entrando…' : 'Iniciar sesión')),
            ],
            if (_errorAuth != null)
              Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_errorAuth!,
                      style:
                          const TextStyle(color: Colores.error, fontSize: 12))),
          ]),
        _Panel(titulo: 'Configuración', hijos: [
          const Text('GPS real'),
          const SizedBox(height: 10),
          Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Intervalo:'),
                for (final s in _intervalosS)
                  ChoiceChip(
                      label: Text('$s s'),
                      selected: transmision.intervalo.inSeconds == s,
                      onSelected: transmision.ocupado
                          ? null
                          : (_) => context
                              .read<TransmisionModelo>()
                              .seleccionarIntervalo(Duration(seconds: s))),
              ]),
          const SizedBox(height: 8),
          const Text(
            'La transmisión continuará aunque salgas de esta pantalla, minimices la aplicación o bloquees el dispositivo. Puedes detenerla desde el modo conductor.',
            style: TextStyle(color: Colores.atenuado, fontSize: 12),
          ),
          const SizedBox(height: 6),
          Text(_descripcion(transmision),
              style: const TextStyle(color: Colores.atenuado, fontSize: 12)),
          const SizedBox(height: 10),
          transmision.ocupado
              ? FilledButton.tonal(
                  onPressed: transmision.estado == EstadoTransmision.deteniendo
                      ? null
                      : _detener,
                  child: const Text('Detener transmisión'))
              : FilledButton(
                  onPressed: _iniciar,
                  child: const Text('Iniciar transmisión')),
        ]),
        _Panel(titulo: 'Estado', hijos: [
          Row(children: [
            Expanded(
                child: Text(
                    switch (est.estado) {
                      EstadoTransmision.detenido => 'Detenido',
                      EstadoTransmision.iniciando => 'Iniciando…',
                      EstadoTransmision.activo => 'Activo',
                      EstadoTransmision.deteniendo => 'Deteniendo…',
                      EstadoTransmision.sinPermiso =>
                        'Sin permiso de ubicación',
                      EstadoTransmision.noAutorizado =>
                        'Autorización rechazada',
                      EstadoTransmision.error => 'Error',
                    },
                    style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
          const SizedBox(height: 6),
          Text(
              'Entregadas al servidor: ${est.enviadas} · En buffer: ${est.pendientes}/${Parametros.maxBufferTransmision} · Descartadas: ${est.descartadas}',
              style: const TextStyle(fontSize: 12)),
          if (est.ultimaDuracionEnvioMs != null)
            Text('Último envío: ${est.ultimaDuracionEnvioMs} ms',
                style: const TextStyle(fontSize: 12, color: Colores.atenuado)),
          if (l != null) ...[
            const SizedBox(height: 6),
            Text(
                'Última lectura: ${l.latitud.toStringAsFixed(5)}, ${l.longitud.toStringAsFixed(5)}',
                style: const TextStyle(fontSize: 12)),
            Text(
                'Velocidad: ${formatearKmh(l.velocidadKmh)} · Precisión: ${l.precisionM == null ? 'Sin dato' : '${l.precisionM!.round()} m'} · ${l.origen == OrigenDato.real ? 'GPS real' : 'simulado'}',
                style: const TextStyle(fontSize: 12, color: Colores.atenuado)),
          ],
          if (est.ultimoError != null)
            Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(est.ultimoError!,
                    style:
                        const TextStyle(color: Colores.error, fontSize: 12))),
        ]),
      ],
    );
  }
}

class _Panel extends StatelessWidget {
  final String titulo;
  final List<Widget> hijos;
  const _Panel({required this.titulo, required this.hijos});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: Colores.panel,
            border: Border.all(color: Colores.linea),
            borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(titulo,
              style:
                  const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          const SizedBox(height: 10),
          ...hijos,
        ]),
      );
}
