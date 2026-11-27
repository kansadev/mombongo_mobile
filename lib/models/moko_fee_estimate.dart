class MokoFeeEstimate {
  const MokoFeeEstimate({
    required this.montantNet,
    required this.fraisCollecte,
    required this.fraisDecaissement,
    required this.fraisTva,
    required this.montantCollecte,
    required this.devise,
  });

  final double montantNet;
  final double fraisCollecte;
  final double fraisDecaissement;
  final double fraisTva;
  final double montantCollecte;
  final String devise;

  factory MokoFeeEstimate.fromJson(Map<String, dynamic> json) {
    double readNum(String key) =>
        (json[key] is num) ? (json[key] as num).toDouble() : 0.0;

    return MokoFeeEstimate(
      montantNet: readNum('montantNet'),
      fraisCollecte: readNum('fraisCollecte'),
      fraisDecaissement: readNum('fraisDecaissement'),
      fraisTva: readNum('fraisTva'),
      montantCollecte: readNum('montantCollecte'),
      devise: json['devise']?.toString() ?? '',
    );
  }
}
