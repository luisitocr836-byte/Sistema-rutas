import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/core.dart';
import '../servicios/proveedor_datos.dart';
import '../utilidades/formato.dart';

/// Estado global de datos (rutas, unidades, estimaciones, incidencias) con suscripciones en vivo.
class DatosModelo extends ChangeNotifier {
  final ProveedorDatos _p;
  DatosModelo(this._p);

  List<RutaConParadas> rutas = const [];
  bool cargando = true;

  /// Mensaje comprensible si la carga falló; null si todo bien.
  String? error;
  final Map<int, Unidad> unidades = {};

  /// Última estimación recibida por id de unidad.
  final Map<int, Estimacion> estimaciones = {};

  /// Última estimación por unidad y parada, para que el pasajero elija destino.
  final Map<int, Map<int, Estimacion>> estimacionesPorUnidad = {};
  List<Incidencia> incidencias = const [];
  EstadoRealtime estadoRealtime = EstadoRealtime.conectando;

  Cancelar? _cancelarUnidades;
  Cancelar? _cancelarEstimaciones;
  bool _destruido = false;
  Timer? _vigencia;

  ModoDatos get modo => _p.modo;

  Future<void> iniciar() async {
    await recargar();
    _vigencia = Timer.periodic(const Duration(seconds: 3), (_) {
      estimaciones.removeWhere((id, e) {
        final t = DateTime.tryParse(e.fechaCalculo);
        return e.esSimulado ||
            t == null ||
            DateTime.now().difference(t).inSeconds > 30 ||
            unidades[id]?.tienePosicion != true;
      });
      estimacionesPorUnidad.removeWhere((id, porParada) {
        porParada.removeWhere((_, e) {
          final t = DateTime.tryParse(e.fechaCalculo);
          return e.esSimulado ||
              t == null ||
              DateTime.now().difference(t).inSeconds > 30 ||
              unidades[id]?.tienePosicion != true;
        });
        return porParada.isEmpty;
      });
      _avisar();
    });
    _cancelarUnidades = _p.suscribirUnidades(
      (u) {
        unidades[u.idUnidad] = u;
        _avisar();
      },
      alEstado: (e) {
        estadoRealtime = e;
        _avisar();
      },
    );
    _cancelarEstimaciones = _p.suscribirEstimaciones((e) {
      estimaciones[e.idUnidad] = e;
      estimacionesPorUnidad.putIfAbsent(
          e.idUnidad, () => {})[e.idParadaObjetivo] = e;
      _avisar();
    });
  }

  Future<void> recargar() async {
    cargando = true;
    error = null;
    _avisar();
    try {
      final r = await Future.wait([
        _p.listarRutas(),
        _p.listarUnidades(),
        _p.listarIncidencias(),
        _p.ultimasEstimaciones(),
      ]);
      rutas = r[0] as List<RutaConParadas>;
      unidades
        ..clear()
        ..addEntries(
            (r[1] as List<Unidad>).map((u) => MapEntry(u.idUnidad, u)));
      incidencias = r[2] as List<Incidencia>;
      estimaciones
        ..clear()
        ..addEntries(_ultimasPorUnidad(r[3] as List<Estimacion>).entries);
      estimacionesPorUnidad
        ..clear()
        ..addAll(_porUnidadYParada(r[3] as List<Estimacion>));
    } catch (e) {
      error = mensajeDeError(e);
    } finally {
      cargando = false;
      _avisar();
    }
  }

  RutaConParadas? rutaPorNumero(String numero) {
    for (final r in rutas) {
      if (r.ruta.numeroRuta == numero) return r;
    }
    return null;
  }

  Estimacion? estimacionParaParada(int idUnidad, int idParada) =>
      estimacionesPorUnidad[idUnidad]?[idParada];

  Estimacion? estimacionSiguiente(int idUnidad, RutaConParadas ruta) {
    final unidad = unidades[idUnidad];
    final estimacionesRuta = estimacionesPorUnidad[idUnidad];
    if (unidad == null ||
        unidad.idRuta != ruta.ruta.idRuta ||
        !unidad.tienePosicion ||
        estimacionesRuta == null) {
      return null;
    }
    final siguiente = seleccionarSiguienteParada(
      ruta.ruta.trazado,
      ruta.paradas,
      Coordenada(unidad.ultimaLatitud!, unidad.ultimaLongitud!),
    );
    if (siguiente == null) return null;
    final pendientes = ruta.paradas
        .where((parada) =>
            parada.ordenSecuencia >= siguiente.parada.ordenSecuencia &&
            estimacionesRuta.containsKey(parada.idParada))
        .toList()
      ..sort((a, b) => a.ordenSecuencia.compareTo(b.ordenSecuencia));
    if (pendientes.isEmpty) return null;
    return estimacionesRuta[pendientes.first.idParada];
  }

  /// Primera unidad asignada a la ruta (o null).
  Unidad? unidadDeRuta(int idRuta) {
    for (final u in unidades.values) {
      if (u.idRuta == idRuta) return u;
    }
    return null;
  }

  void _avisar() {
    if (!_destruido) notifyListeners();
  }

  Map<int, Estimacion> _ultimasPorUnidad(List<Estimacion> filas) {
    final resultado = <int, Estimacion>{};
    for (final estimacion in filas) {
      resultado.putIfAbsent(estimacion.idUnidad, () => estimacion);
    }
    return resultado;
  }

  Map<int, Map<int, Estimacion>> _porUnidadYParada(List<Estimacion> filas) {
    final resultado = <int, Map<int, Estimacion>>{};
    for (final estimacion in filas) {
      resultado
          .putIfAbsent(estimacion.idUnidad, () => {})
          .putIfAbsent(estimacion.idParadaObjetivo, () => estimacion);
    }
    return resultado;
  }

  @override
  void dispose() {
    _destruido = true;
    _vigencia?.cancel();
    _cancelarUnidades?.call();
    _cancelarEstimaciones?.call();
    super.dispose();
  }
}
