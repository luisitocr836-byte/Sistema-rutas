import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/core.dart';
import 'proveedor_datos.dart';

typedef _Fila = Map<String, dynamic>;

double? _d(Object? x) =>
    x is num ? x.toDouble() : (x is String ? double.tryParse(x) : null);
int? _i(Object? x) =>
    x is num ? x.toInt() : (x is String ? int.tryParse(x) : null);

Unidad _aUnidad(_Fila d) => Unidad(
      idUnidad: _i(d['id_unidad'])!,
      idRuta: _i(d['id_ruta']),
      numeroEconomico: (d['numero_economico'] ?? '').toString(),
      estadoOperativo: ['en_ruta', 'desvio'].contains(d['estado_operativo'])
          ? 'activa'
          : (d['estado_operativo'] ?? '').toString(),
      ultimaLatitud: _d(d['ultima_latitud']),
      ultimaLongitud: _d(d['ultima_longitud']),
      ultimaVelocidadKmh: _d(d['ultima_velocidad_kmh']),
      ultimaActualizacion: d['ultima_actualizacion'] as String?,
      ultimoOrigenDato: OrigenDato.desdeDb(d['ultimo_origen_dato'] as String?),
    );

Estimacion _aEstimacion(_Fila d) => Estimacion(
      idEstimacion: _i(d['id_estimacion'])!,
      idUnidad: _i(d['id_unidad'])!,
      idRuta: _i(d['id_ruta']),
      idRecorrido: d['id_recorrido']?.toString(),
      idCicloOperativo: d['id_ciclo_operativo']?.toString(),
      idParadaObjetivo: _i(d['id_parada_objetivo'])!,
      distanciaRestanteM: _d(d['distancia_restante_m']) ?? 0,
      velocidadSuavizadaKmh: _d(d['velocidad_suavizada_kmh']),
      condicionTrafico: CondicionTrafico.desdeDb(
          d['condicion_trafico'] == 'congestion_alta'
              ? 'denso'
              : d['condicion_trafico'] as String?),
      fuenteCalculo: FuenteCalculo.desdeDb(switch (d['fuente_calculo']) {
        'OSRM' => 'osrm',
        'PostGIS_OSRM' => 'osrm',
        'Google_Distance_Matrix' => 'google_distance_matrix',
        'PostGIS_Base' => 'respaldo_ruta',
        _ => d['fuente_calculo'] as String?
      }),
      etaEstimadoMin: _d(d['eta_estimado_min']) ?? 0,
      tiempoRealMin: _d(d['tiempo_real_min']),
      errorAbsolutoMin: _d(d['error_absoluto_min']),
      errorPorcentual: _d(d['error_porcentual']),
      latenciaRespuestaMs: _i(d['latencia_respuesta_ms']),
      fechaCalculo: (d['fecha_calculo'] ?? '').toString(),
      esSimulado: d['es_simulado'] == true,
    );

EstadoRecorrido _aEstadoRecorrido(_Fila d) => EstadoRecorrido(
      idUnidad: _i(d['id_unidad'])!,
      idRuta: _i(d['id_ruta'])!,
      idRecorrido: d['id_recorrido']?.toString(),
      sentido: d['sentido']?.toString(),
      estado: (d['estado'] ?? 'indeterminado').toString(),
      idCicloOperativo: d['id_ciclo_operativo']?.toString(),
      progresoM: _d(d['progreso_m']),
      actualizadoEn: (d['actualizado_en'] ?? '').toString(),
    );

class DatosSupabase implements ProveedorDatos {
  final SupabaseClient _db;
  DatosSupabase(this._db);

  @override
  Future<List<RutaConParadas>> listarRutas() async {
    // 1. Consultamos las rutas y la nueva vista de paradas en paralelo
    final rutas = await _db.from('v_rutas').select().order('numero_ruta');
    final paradasData =
        await _db.from('v_paradas').select().order('orden_secuencia');
    final recorridosData = await _db
        .from('v_recorridos')
        .select()
        .eq('activo', true)
        .order('sentido');
    final paradasRecorridoData =
        await _db.from('v_recorrido_paradas').select().order('orden_secuencia');

    return [
      for (final r in rutas)
        RutaConParadas(
          ruta: Ruta(
            idRuta: _i(r['id_ruta'])!,
            numeroRuta: r['numero_ruta'].toString(),
            nombre:
                r['numero_ruta'].toString(), // Ya no duplica la palabra "Ruta"
            origen: '',
            destino: '',
            distanciaKm: null,
            colorHex: r['color_hex'] as String?,
            horarioInicio: null,
            horarioFin: null,
            frecuenciaPromedioMin: null,
            activa: true,
            trazado: _extraerCoordenadas(r['trazado_geojson']),
            fuenteDatos:
                FuenteDatos.desdeDb(r['fuente_datos'] as String?),
          ),
          // 2. Filtramos y asignamos las paradas que pertenecen a esta ruta
          paradas: [
            for (final p in paradasData)
              if (_i(p['id_ruta']) == _i(r['id_ruta']))
                Parada(
                  idParada: _i(p['id_parada'])!,
                  idRuta: _i(p['id_ruta'])!,
                  nombre: p['nombre'].toString(),
                  referenciaVial: p['referencia_vial'] as String?,
                  ordenSecuencia: _i(p['orden_secuencia'])!,
                  esNodoTransferencia: p['es_nodo_transferencia'] == true,
                  latitud: _d(p['latitud'])!,
                  longitud: _d(p['longitud'])!,
                ),
          ],
          recorridos: [
            for (final recorrido in recorridosData)
              if (_i(recorrido['id_ruta']) == _i(r['id_ruta']))
                Recorrido(
                  idRecorrido: recorrido['id_recorrido'].toString(),
                  idRuta: _i(recorrido['id_ruta'])!,
                  sentido: recorrido['sentido'].toString(),
                  nombreTerminalOrigen:
                      recorrido['nombre_terminal_origen'].toString(),
                  nombreTerminalDestino:
                      recorrido['nombre_terminal_destino'].toString(),
                  terminalOrigen:
                      _extraerPunto(recorrido['terminal_origen_geojson']),
                  terminalDestino:
                      _extraerPunto(recorrido['terminal_destino_geojson']),
                  trazado: _extraerCoordenadas(recorrido['trazado_geojson']),
                  paradas: [
                    for (final p in paradasRecorridoData)
                      if (p['id_recorrido'].toString() ==
                          recorrido['id_recorrido'].toString())
                        Parada(
                          idParada: _i(p['id_parada'])!,
                          idRuta: _i(p['id_ruta'])!,
                          nombre: p['nombre'].toString(),
                          referenciaVial: p['referencia_vial'] as String?,
                          ordenSecuencia: _i(p['orden_secuencia'])!,
                          esNodoTransferencia:
                              p['es_nodo_transferencia'] == true,
                          latitud:
                              _extraerPunto(p['ubicacion_geojson']).latitud,
                          longitud:
                              _extraerPunto(p['ubicacion_geojson']).longitud,
                        ),
                  ],
                ),
          ],
        ),
    ];
  }

  // Método auxiliar dentro de la clase para parsear el JSON de PostGIS a una lista de Coordenadas
  List<Coordenada> _extraerCoordenadas(dynamic geoJson) {
    if (geoJson == null || geoJson['coordinates'] == null) return [];

    List<dynamic> rawCoords = geoJson['coordinates'];
    List<Coordenada> puntosRuta = [];

    for (var punto in rawCoords) {
      double lng = (punto[0] as num).toDouble();
      double lat = (punto[1] as num).toDouble();
      // Tu sistema usa la clase Coordenada(lat, lng) en lugar de LatLng de Google Maps directamente en el modelo
      puntosRuta.add(Coordenada(lat, lng));
    }

    return puntosRuta;
  }

  Coordenada _extraerPunto(dynamic geoJson) {
    if (geoJson is! Map || geoJson['coordinates'] is! List) {
      throw StateError(
          'Geometría puntual vacía en la configuración del recorrido.');
    }
    final raw = geoJson['coordinates'] as List<dynamic>;
    if (raw.length < 2 || raw[0] is! num || raw[1] is! num) {
      throw StateError(
          'Geometría puntual inválida en la configuración del recorrido.');
    }
    return Coordenada((raw[1] as num).toDouble(), (raw[0] as num).toDouble());
  }

  @override
  Future<List<Unidad>> listarUnidades() async {
    final filas = await _db.from('unidades').select();
    return filas.map(_aUnidad).toList();
  }

  @override
  Future<List<EstadoRecorrido>> listarEstadosRecorrido() async {
    final filas = await _db.from('unidad_recorrido_estado').select();
    return filas.map(_aEstadoRecorrido).toList();
  }

  @override
  Future<List<Incidencia>> listarIncidencias() async {
    // Si no tienes la vista 'v_incidencias', cambia esto por 'incidencias_viales'
    final filas = await _db
        .from('incidencias_viales')
        .select()
        .eq('activa', true)
        .order('fecha_reporte', ascending: false);
    return [
      for (final i in filas)
        Incidencia(
          idIncidencia: _i(i['id_incidencia'])!,
          idRutaAfectada: _i(i['id_ruta_afectada']),
          tipoIncidencia: i['tipo_incidencia'].toString(),
          descripcion: i['descripcion'].toString(),
          retrasoEstimadoMin: _d(i['retraso_estimado_min']),
          // Como incidencias usa geometría puntual, habría que extraerla similar al trazado si la usas
          ubicacion: null,
          activa: i['activa'] == true,
          fechaReporte: i['fecha_reporte'].toString(),
          fuenteDatos:
              FuenteDatos.desdeDb(i['fuente_datos'] as String?),
        ),
    ];
  }

  @override
  Future<List<Estimacion>> ultimasEstimaciones() async {
    final desde = DateTime.now()
        .toUtc()
        .subtract(const Duration(minutes: 10))
        .toIso8601String();
    final filas = await _db
        .from('estimaciones_eta')
        .select()
        .eq('origen_dato', 'real')
        .eq('es_simulado', false)
        .gte('fecha_calculo', desde)
        .order('fecha_calculo', ascending: false)
        .limit(200);
    final vistas = <String>{};
    final resultado = <Estimacion>[];
    for (final f in filas) {
      final estimacion = _aEstimacion(f);
      final clave = '${estimacion.idUnidad}:${estimacion.idParadaObjetivo}';
      if (vistas.add(clave)) resultado.add(estimacion);
    }
    return resultado;
  }

  @override
  Cancelar suscribirUnidades(void Function(Unidad) alCambiar,
      {void Function(EstadoRealtime)? alEstado}) {
    final canal = _db
        .channel('app-unidades')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'unidades',
          callback: (payload) {
            final n = payload.newRecord;
            if (n.containsKey('id_unidad')) alCambiar(_aUnidad(n));
          },
        )
        .subscribe((estado, error) {
      alEstado?.call(switch (estado) {
        RealtimeSubscribeStatus.subscribed => EstadoRealtime.conectado,
        RealtimeSubscribeStatus.channelError => EstadoRealtime.error,
        RealtimeSubscribeStatus.timedOut => EstadoRealtime.error,
        RealtimeSubscribeStatus.closed => EstadoRealtime.cerrado,
      });
    });
    return () {
      _db.removeChannel(canal);
    };
  }

  @override
  Cancelar suscribirEstimaciones(void Function(Estimacion) alLlegar) {
    final canal = _db
        .channel('app-estimaciones')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'estimaciones_eta',
          callback: (payload) {
            final n = payload.newRecord;
            if (n.containsKey('id_estimacion') &&
                n['origen_dato'] == 'real' &&
                n['es_simulado'] == false) {
              alLlegar(_aEstimacion(n));
            }
          },
        )
        .subscribe();
    return () {
      _db.removeChannel(canal);
    };
  }

  @override
  Cancelar suscribirEstadoRecorridos(
    void Function(EstadoRecorrido) alCambiar,
  ) {
    final canal = _db
        .channel('app-estados-recorrido')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'unidad_recorrido_estado',
          callback: (payload) {
            final n = payload.newRecord;
            if (n.containsKey('id_unidad')) {
              alCambiar(_aEstadoRecorrido(n));
            }
          },
        )
        .subscribe();
    return () {
      _db.removeChannel(canal);
    };
  }
}
