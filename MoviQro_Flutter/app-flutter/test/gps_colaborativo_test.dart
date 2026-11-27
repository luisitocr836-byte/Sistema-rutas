import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:moviqro/estado/gps_colaborativo_modelo.dart';
import 'package:moviqro/servicios/gps_colaborativo.dart';

class GatewayFalso implements GatewayGpsColaborativo {
  String? id;
  bool anonimo = false;
  bool consentimiento = false;
  bool falloRevocacion = false;
  final List<bool> cambiosConsentimiento = [];
  int iniciosSesion = 0;
  int fallosEnvio = 0;
  final List<String> intentosSampleId = [];
  final List<Map<String, Object?>> observaciones = [];
  List<UnidadGpsPrincipal> unidades = [];

  @override
  String? get usuarioId => id;

  @override
  bool get usuarioAnonimo => anonimo;

  @override
  Future<void> iniciarSesionAnonima() async {
    iniciosSesion++;
    id = 'sesion-anonima';
    anonimo = true;
  }

  @override
  Future<void> guardarConsentimiento(bool activo) async {
    cambiosConsentimiento.add(activo);
    if (!activo && falloRevocacion) {
      throw StateError('Sin conexión');
    }
    consentimiento = activo;
  }

  @override
  Future<List<UnidadGpsPrincipal>> consultarUnidadesPrincipales() async =>
      unidades;

  @override
  Future<bool> enviarObservacion(Map<String, Object?> observacion) async {
    intentosSampleId.add(observacion['sample_id'] as String);
    if (fallosEnvio > 0) {
      fallosEnvio--;
      throw StateError('Sin conexión');
    }
    observaciones.add(observacion);
    return true;
  }
}

class FuenteFalsa implements FuentePosicionGps {
  final StreamController<Position> controlador =
      StreamController<Position>.broadcast();

  @override
  Stream<Position> posiciones() => controlador.stream;
}

Position posicion({
  double latitud = 20,
  double longitud = -100,
  double precision = 5,
  bool mocked = false,
}) =>
    Position(
      latitude: latitud,
      longitude: longitud,
      timestamp: DateTime.now().toUtc(),
      accuracy: precision,
      altitude: 0,
      altitudeAccuracy: 1,
      heading: 90,
      headingAccuracy: 5,
      speed: 2,
      speedAccuracy: 0.5,
      isMocked: mocked,
    );

UnidadGpsPrincipal unidad({double latitud = 20, double longitud = -100}) =>
    UnidadGpsPrincipal(
      idUnidad: 3,
      idRuta: 38,
      latitud: latitud,
      longitud: longitud,
      timestamp: DateTime.now().toUtc(),
      velocidadKmh: 7.2,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  group('GpsColaborativoModelo', () {
    late GatewayFalso gateway;
    late FuenteFalsa fuente;
    late GpsColaborativoModelo modelo;
    late StreamController<String?> cambiosSesion;

    setUp(() {
      gateway = GatewayFalso();
      fuente = FuenteFalsa();
      cambiosSesion = StreamController<String?>.broadcast();
      modelo = GpsColaborativoModelo(
        crearGateway: () => gateway,
        crearFuente: () => fuente,
        verificarPermisos: () async {},
        verificarPermisosActuales: () async {},
        cambiosUsuario: cambiosSesion.stream,
      );
    });

    tearDown(() async {
      modelo.dispose();
      await fuente.controlador.close();
      await cambiosSesion.close();
    });

    test('no inicia automáticamente y crea sesión solo tras consentimiento',
        () {
      expect(modelo.activo, isFalse);
      expect(gateway.iniciosSesion, 0);
    });

    test('inicia con sesión anónima y envía solo dentro del radio', () async {
      gateway.unidades = [unidad()];
      await modelo.activar();
      expect(gateway.iniciosSesion, 1);
      expect(gateway.consentimiento, isTrue);
      fuente.controlador.add(posicion());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(gateway.observaciones, hasLength(1));
      expect(gateway.observaciones.single['id_unidad'], 3);
    });

    test('no envía fuera del rango local', () async {
      gateway.unidades = [unidad(latitud: 20.01)];
      await modelo.activar();
      fuente.controlador.add(posicion());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(gateway.observaciones, isEmpty);
    });

    test('descarta precisión insuficiente antes de consultar o enviar',
        () async {
      gateway.unidades = [unidad()];
      await modelo.activar();
      fuente.controlador.add(posicion(precision: 25));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(gateway.observaciones, isEmpty);
    });

    test('detener revoca consentimiento y cancela el stream', () async {
      await modelo.activar();
      await modelo.desactivar();
      expect(modelo.activo, isFalse);
      expect(gateway.consentimiento, isFalse);
    });

    test('cambiar de usuario detiene la colaboración', () async {
      await modelo.activar();
      gateway
        ..id = 'conductor'
        ..anonimo = false;
      cambiosSesion.add('conductor');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(modelo.activo, isFalse);
    });

    test('no sustituye la sesión de un usuario registrado', () async {
      gateway
        ..id = 'conductor'
        ..anonimo = false;
      await expectLater(modelo.activar(), throwsStateError);
      expect(gateway.iniciosSesion, 0);
      expect(modelo.activo, isFalse);
    });

    test('revocación de permisos impide iniciar y reporta el error', () async {
      modelo.dispose();
      modelo = GpsColaborativoModelo(
        crearGateway: () => gateway,
        crearFuente: () => fuente,
        verificarPermisos: () async => throw StateError('Permiso revocado'),
        verificarPermisosActuales: () async {},
      );
      await expectLater(modelo.activar(), throwsStateError);
      expect(modelo.activo, isFalse);
      expect(modelo.error, contains('Permiso revocado'));
    });

    test('un error terminal del flujo GPS detiene la colaboración', () async {
      await modelo.activar();
      fuente.controlador.addError(StateError('Permiso revocado'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(modelo.activo, isFalse);
      expect(gateway.consentimiento, isFalse);
    });

    test('reutiliza el mismo sample_id tras un error transitorio', () async {
      gateway
        ..unidades = [unidad()]
        ..fallosEnvio = 1;
      var ahora = DateTime.now().toUtc();
      modelo.dispose();
      modelo = GpsColaborativoModelo(
        crearGateway: () => gateway,
        crearFuente: () => fuente,
        verificarPermisos: () async {},
        verificarPermisosActuales: () async {},
        reloj: () => ahora,
      );
      await modelo.activar();
      final lectura = posicion();
      fuente.controlador.add(lectura);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(gateway.observaciones, isEmpty);
      ahora = ahora.add(const Duration(seconds: 3));
      fuente.controlador.add(lectura);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(gateway.observaciones, hasLength(1));
      expect(gateway.intentosSampleId, hasLength(2));
      expect(gateway.intentosSampleId.first, gateway.intentosSampleId.last);
    });

    test('ignora muestras marcadas como simuladas', () async {
      gateway.unidades = [unidad()];
      await modelo.activar();
      fuente.controlador.add(posicion(mocked: true));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(gateway.observaciones, isEmpty);
    });

    test('detiene la captura si se revoca el permiso mientras está activa',
        () async {
      var permisoVigente = true;
      modelo.dispose();
      modelo = GpsColaborativoModelo(
        crearGateway: () => gateway,
        crearFuente: () => fuente,
        verificarPermisos: () async {},
        verificarPermisosActuales: () async {
          if (!permisoVigente) throw StateError('Permiso revocado');
        },
      );
      gateway.unidades = [unidad()];
      await modelo.activar();
      permisoVigente = false;
      fuente.controlador.add(posicion());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(modelo.activo, isFalse);
      expect(gateway.observaciones, isEmpty);
      expect(gateway.consentimiento, isFalse);
    });

    test('conserva revocación offline ligada a su sesión anónima', () async {
      gateway.falloRevocacion = true;
      await modelo.activar();
      await modelo.desactivar();
      expect(gateway.consentimiento, isTrue);
      final preferencias = await SharedPreferences.getInstance();
      expect(
        preferencias.getString('gps_colaborativo_revocacion_pendiente'),
        'sesion-anonima',
      );

      gateway
        ..falloRevocacion = false
        ..id = 'otra-sesion'
        ..anonimo = true
        ..cambiosConsentimiento.clear();
      await modelo.activar();
      expect(gateway.cambiosConsentimiento, [true]);
      expect(
        preferencias.getString('gps_colaborativo_revocacion_pendiente'),
        'sesion-anonima',
      );
    });
  });
}
