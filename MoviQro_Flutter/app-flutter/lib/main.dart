import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config/entorno.dart';
import 'config/tema.dart';
import 'estado/datos_modelo.dart';
import 'estado/gps_colaborativo_modelo.dart';
import 'estado/transmision_modelo.dart';
import 'pantallas/raiz.dart';
import 'servicios/datos_supabase.dart';
import 'servicios/favoritos.dart';
import 'servicios/gps_colaborativo.dart';
import 'servicios/proveedor_datos.dart';
import 'servicios/transmisor_gps.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  ProveedorDatos proveedor;
  if (Entorno.supabaseConfigurado) {
    await Supabase.initialize(
      url: Entorno.supabaseUrl,
      publishableKey: Entorno.supabaseAnonKey,
    );
    proveedor = DatosSupabase(Supabase.instance.client);
  } else {
    runApp(const MaterialApp(
        home: Scaffold(
            body: Center(
                child: Text('Servicio no disponible: configura Supabase.')))));
    return;
  }

  final supabase = Supabase.instance.client;
  final favoritos = Favoritos();
  final datos = DatosModelo(proveedor);

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<Favoritos>.value(value: favoritos),
        ChangeNotifierProvider<DatosModelo>.value(value: datos),
        ChangeNotifierProvider<TransmisionModelo>(
          create: (_) => TransmisionModelo(
            usuarioActual: () => supabase.auth.currentUser?.id,
            cambiosUsuario: supabase.auth.onAuthStateChange
                .map((estado) => estado.session?.user.id),
            crearServicio: (idUnidad, intervalo, alCambiar) => TransmisorGps(
              idUnidad: idUnidad,
              intervalo: intervalo,
              modo: ModoTransmision.real,
              enviar: enviarASupabase(supabase),
              alCambiar: alCambiar,
            ),
            intervaloInicial: Duration(
              seconds: [3, 4, 5, 10].contains(Entorno.intervaloTransmisionS)
                  ? Entorno.intervaloTransmisionS
                  : 4,
            ),
          ),
        ),
        ChangeNotifierProvider<GpsColaborativoModelo>(
          create: (_) => GpsColaborativoModelo(
            crearGateway: () => GatewaySupabaseGpsColaborativo(supabase),
            cambiosUsuario: supabase.auth.onAuthStateChange
                .map((estado) => estado.session?.user.id),
          ),
        ),
      ],
      child: const MoviqroApp(),
    ),
  );

  // La carga ocurre después de pintar la primera pantalla (muestra "Cargando…").
  favoritos.cargar();
  datos.iniciar();
}

class MoviqroApp extends StatelessWidget {
  const MoviqroApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'MoviQro',
        debugShowCheckedModeBanner: false,
        theme: temaMoviqro(),
        home: const PantallaRaiz(),
      );
}
