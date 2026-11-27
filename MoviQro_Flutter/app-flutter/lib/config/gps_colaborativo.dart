class ConfigGpsColaborativo {
  static const double radioMaximoM = 15;
  static const Duration intervalo = Duration(seconds: 4);
  static const double precisionMaximaM = 20;
  static const Duration antiguedadMaxima = Duration(seconds: 15);
  static const Duration toleranciaTemporal = Duration(seconds: 5);
  static const double diferenciaMaximaVelocidadKmh = 10;
  static const double velocidadMaximaKmh = 110;
  static const int observacionesConsecutivasMinimas = 3;
  static const double pesoPrincipal = 0.75;
  static const double pesoColaborativoMaximo = 0.25;
}
