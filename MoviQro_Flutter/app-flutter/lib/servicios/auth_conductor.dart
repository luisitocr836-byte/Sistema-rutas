import 'package:supabase_flutter/supabase_flutter.dart';

class AuthConductor {
  final SupabaseClient _supabase = Supabase.instance.client;

  /// Autentica al conductor y verifica su autorización.
  Future<Map<String, dynamic>> iniciarSesion({
    required String correo,
    required String contrasena,
  }) async {
    final respuesta = await _supabase.auth.signInWithPassword(
      email: correo.trim(),
      password: contrasena,
    );

    final usuario = respuesta.user;

    if (usuario == null || respuesta.session == null) {
      throw Exception('No fue posible iniciar sesión.');
    }

    try {
      final conductor = await _supabase
          .from('conductores')
          .select()
          .eq('auth_user_id', usuario.id)
          .eq('activo', true)
          .maybeSingle();

      if (conductor == null) {
        throw Exception('Conductor no autorizado.');
      }

      return conductor;
    } catch (_) {
      await _supabase.auth.signOut();
      rethrow;
    }
  }

  /// Recupera el perfil de una sesión existente.
  Future<Map<String, dynamic>?> obtenerConductor() async {
    final usuario = _supabase.auth.currentUser;

    if (usuario == null) {
      return null;
    }

    return await _supabase
        .from('conductores')
        .select()
        .eq('auth_user_id', usuario.id)
        .eq('activo', true)
        .maybeSingle();
  }

  bool get sesionActiva => _supabase.auth.currentSession != null;

  Future<void> cerrarSesion() async {
    await _supabase.auth.signOut();
  }
}
