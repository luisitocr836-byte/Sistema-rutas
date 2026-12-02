import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';

import '../config/tema.dart';
import '../core/core.dart';
import '../estado/datos_modelo.dart';
import '../utilidades/formato.dart';
import '../widgets/comunes.dart';
import '../widgets/mapa_ruta.dart';
import '../widgets/panel_seguimiento.dart';
import '../widgets/tarjeta_ruta.dart';

/// Seguimiento de una ruta: mapa con la unidad y panel con el ETA a la siguiente parada.
class PantallaSeguimiento extends StatefulWidget {
  final String? numeroRutaInicial;
  const PantallaSeguimiento({super.key, this.numeroRutaInicial});

  @override
  State<PantallaSeguimiento> createState() => _PantallaSeguimientoState();
}

class _PantallaSeguimientoState extends State<PantallaSeguimiento> {
  String? _numero;
  int? _idParadaSeleccionada;
  Coordenada? _miUbicacion;
  bool _ubicando = false;

  @override
  void initState() {
    super.initState();
    _numero = widget.numeroRutaInicial;
  }

  Future<void> _obtenerUbicacion() async {
    setState(() => _ubicando = true);
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw 'El GPS del dispositivo está desactivado.';
      }
      var permiso = await Geolocator.checkPermission();
      if (permiso == LocationPermission.denied) {
        permiso = await Geolocator.requestPermission();
      }
      if (permiso == LocationPermission.denied ||
          permiso == LocationPermission.deniedForever) {
        throw 'Sin permiso de ubicación. Actívalo para buscar paradas cercanas.';
      }
      final posicion = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 15),
        ),
      );
      if (!mounted) return;
      setState(() {
        _miUbicacion = Coordenada(posicion.latitude, posicion.longitude);
      });
    } catch (error) {
      if (mounted) {
        mostrarAviso(
          context,
          error is String ? error : 'No se pudo obtener tu ubicación.',
        );
      }
    } finally {
      if (mounted) setState(() => _ubicando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final datos = context.watch<DatosModelo>();
    final rp = (_numero != null ? datos.rutaPorNumero(_numero!) : null) ??
        (datos.rutas.isEmpty ? null : datos.rutas.first);
    final unidad = rp == null ? null : datos.unidadDeRuta(rp.ruta.idRuta);
    final estadoRecorrido = unidad == null || rp == null
        ? null
        : datos.estadoActualRecorrido(unidad.idUnidad, rp.ruta.idRuta);
    final recorrido = unidad == null || rp == null
        ? null
        : datos.recorridoActivo(unidad.idUnidad, rp);
    final paradasActivas = recorrido?.paradas ?? const <Parada>[];
    final paradaSeleccionada =
        paradasActivas.any((parada) => parada.idParada == _idParadaSeleccionada)
            ? _idParadaSeleccionada
            : null;
    final est = unidad == null || rp == null
        ? null
        : paradaSeleccionada == null
            ? datos.estimacionSiguiente(unidad.idUnidad, rp)
            : datos.estimacionActual(unidad.idUnidad, paradaSeleccionada);
    final etasActivas = <int, Estimacion>{
      for (final parada in paradasActivas)
        if (unidad != null)
          if (datos.estimacionActual(unidad.idUnidad, parada.idParada)
              case final eta?)
            parada.idParada: eta,
    };
    Parada? paradaCercana;
    if (_miUbicacion != null && paradasActivas.isNotEmpty) {
      for (final parada in paradasActivas) {
        if (paradaCercana == null ||
            distanciaHaversineM(_miUbicacion!, parada) <
                distanciaHaversineM(_miUbicacion!, paradaCercana)) {
          paradaCercana = parada;
        }
      }
    }
    final etaParadaCercana = unidad == null || paradaCercana == null
        ? null
        : datos.estimacionActual(unidad.idUnidad, paradaCercana.idParada);

    return PantallaBase(
      titulo: 'Seguimiento',
      conVolver: Navigator.of(context).canPop(),
      alActualizar: datos.recargar,
      hijos: [
        if (datos.cargando && datos.rutas.isEmpty)
          const EstadoCarga('Cargando…')
        else if (datos.error != null && datos.rutas.isEmpty)
          EstadoError(mensaje: datos.error!, alReintentar: datos.recargar)
        else if (rp == null)
          const EstadoVacio('No hay rutas disponibles.')
        else ...[
          Wrap(spacing: 8, children: [
            for (final r in datos.rutas)
              ChoiceChip(
                label: Text('Ruta ${r.ruta.numeroRuta}'),
                selected: r.ruta.numeroRuta == rp.ruta.numeroRuta,
                onSelected: (_) => setState(() {
                  _numero = r.ruta.numeroRuta;
                  _idParadaSeleccionada = null;
                }),
              ),
          ]),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Conexión en vivo: ${datos.estadoRealtime.name}',
              style: const TextStyle(color: Colores.atenuado, fontSize: 11),
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _ubicando ? null : _obtenerUbicacion,
              icon: _ubicando
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.my_location),
              label: Text(_miUbicacion == null
                  ? 'Buscar paradas cerca de mí'
                  : 'Actualizar mi ubicación'),
            ),
          ),
          DropdownButtonFormField<int>(
            initialValue: paradaSeleccionada,
            decoration: const InputDecoration(labelText: 'Estimar llegada a'),
            items: [
              const DropdownMenuItem<int>(
                value: null,
                child: Text('Siguiente parada'),
              ),
              for (final parada in paradasActivas)
                DropdownMenuItem<int>(
                  value: parada.idParada,
                  child: Text(parada.nombre),
                ),
            ],
            onChanged: (id) => setState(() => _idParadaSeleccionada = id),
          ),
          const SizedBox(height: 10),
          MapaRuta(
            rutas: [rp],
            unidades: unidad == null ? const {} : {unidad.idUnidad: unidad},
            altura: 280,
            idParadaObjetivo: paradaSeleccionada ?? est?.idParadaObjetivo,
            miUbicacion: _miUbicacion,
            recorridosActivos:
                recorrido == null ? const {} : {rp.ruta.idRuta: recorrido},
            estadosRecorrido: datos.estadosRecorrido,
            etasPorParada: etasActivas,
            mostrarSoloRecorridosActivos: true,
          ),
          const SizedBox(height: 14),
          PanelSeguimiento(
            rutaConParadas: rp,
            idParadaObjetivo: paradaSeleccionada,
          ),
          if (_miUbicacion != null) ...[
            const SizedBox(height: 12),
            if (paradaCercana != null)
              Text(
                'Parada más cercana a ti: ${paradaCercana.nombre}'
                '${etaParadaCercana == null ? ' · ETA no disponible aún' : ' · ${formatearMinutos(etaParadaCercana.etaEstimadoMin)}'}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              )
            else
              const Text('No hay paradas del sentido activo para comparar.',
                  style: TextStyle(color: Colores.atenuado)),
          ] else
            const Text(
              'Comparte tu ubicación para encontrar la parada más cercana.',
              style: TextStyle(color: Colores.atenuado, fontSize: 12),
            ),
          const SizedBox(height: 16),
          const Text('Paradas',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          if (estadoRecorrido == null || estadoRecorrido.indeterminado)
            const Text(
              'Sentido por determinar; la lista de paradas y los ETA se mostrarán al confirmar el recorrido.',
              style: TextStyle(color: Colores.alerta),
            )
          else
            ListaParadas(
              paradas: paradasActivas,
              idParadaObjetivo: paradaSeleccionada ?? est?.idParadaObjetivo,
              color: colorDeHex(rp.ruta.colorHex),
              etasPorParada: etasActivas,
            ),
        ],
      ],
    );
  }
}
