import '../core/core.dart';

enum EstadoRealtime { conectando, conectado, error, cerrado }

typedef Cancelar = void Function();

/// Contrato de acceso a datos de la UI.
abstract class ProveedorDatos {
  Future<List<RutaConParadas>> listarRutas();
  Future<List<Unidad>> listarUnidades();
  Future<List<Incidencia>> listarIncidencias();
  Future<List<EstadoRecorrido>> listarEstadosRecorrido();

  /// Última estimación por unidad (puede no haber ninguna).
  Future<List<Estimacion>> ultimasEstimaciones();
  Cancelar suscribirUnidades(void Function(Unidad) alCambiar,
      {void Function(EstadoRealtime)? alEstado});
  Cancelar suscribirEstimaciones(void Function(Estimacion) alLlegar);
  Cancelar suscribirEstadoRecorridos(void Function(EstadoRecorrido) alCambiar);
}
