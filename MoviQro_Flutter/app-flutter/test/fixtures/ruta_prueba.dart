import 'package:moviqro/core/core.dart';

const List<Coordenada> _trazado = [
  Coordenada(20.38, -100.00),
  Coordenada(20.38, -99.99),
  Coordenada(20.38, -99.98),
  Coordenada(20.38, -99.97),
];

final RutaConParadas rutaPrueba = RutaConParadas(
  ruta: Ruta(
    idRuta: 999,
    numeroRuta: 'PRUEBA',
    nombre: 'Ruta de prueba',
    origen: 'Inicio',
    destino: 'Fin',
    colorHex: null,
    distanciaKm: null,
    horarioInicio: null,
    horarioFin: null,
    frecuenciaPromedioMin: null,
    trazado: _trazado,
    fuenteDatos: FuenteDatos.levantamientoEquipo,
  ),
  paradas: const [
    Parada(
      idParada: 101,
      idRuta: 999,
      nombre: 'Parada 1',
      ordenSecuencia: 1,
      latitud: 20.38,
      longitud: -100.00,
    ),
    Parada(
      idParada: 102,
      idRuta: 999,
      nombre: 'Parada 2',
      ordenSecuencia: 2,
      latitud: 20.38,
      longitud: -99.99,
    ),
    Parada(
      idParada: 103,
      idRuta: 999,
      nombre: 'Parada 3',
      ordenSecuencia: 3,
      latitud: 20.38,
      longitud: -99.98,
    ),
    Parada(
      idParada: 104,
      idRuta: 999,
      nombre: 'Parada 4',
      ordenSecuencia: 4,
      latitud: 20.38,
      longitud: -99.97,
    ),
  ],
);
