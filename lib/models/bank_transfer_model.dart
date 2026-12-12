class BankTransferSnapshot {
  final String beneficiario;
  final String istituto;
  final String iban;
  final String bic;
  final String valuta;

  BankTransferSnapshot({
    required this.beneficiario,
    required this.istituto,
    required this.iban,
    required this.bic,
    required this.valuta,
  });

  factory BankTransferSnapshot.fromJson(Map<String, dynamic>? json) {
    final m = json ?? const <String, dynamic>{};
    return BankTransferSnapshot(
      beneficiario: (m['beneficiario'] ?? 'WECOOP').toString(),
      istituto: (m['istituto'] ?? 'BPER Banca').toString(),
      iban: (m['iban'] ?? '').toString(),
      bic: (m['bic'] ?? '').toString(),
      valuta: (m['valuta'] ?? 'EUR').toString(),
    );
  }
}

class BankTransferRequest {
  final int id;
  final String publicRef;
  final int requestId;
  final int? paymentId;
  final double importo;
  final String stato;
  final String? statoLabel;
  final BankTransferSnapshot bankSnapshot;
  final String causale;
  final int? contabileDocumentId;
  final DateTime? createdAt;

  BankTransferRequest({
    required this.id,
    required this.publicRef,
    required this.requestId,
    this.paymentId,
    required this.importo,
    required this.stato,
    this.statoLabel,
    required this.bankSnapshot,
    required this.causale,
    this.contabileDocumentId,
    this.createdAt,
  });

  factory BankTransferRequest.fromJson(Map<String, dynamic> json) {
    int parseInt(dynamic value) {
      if (value is int) return value;
      if (value is num) return value.toInt();
      if (value is String) return int.tryParse(value) ?? 0;
      return 0;
    }

    double parseImporto(dynamic value) {
      if (value is num) return value.toDouble();
      if (value is String) return double.tryParse(value) ?? 0.0;
      return 0.0;
    }

    final snapRaw = json['bank_snapshot'];
    return BankTransferRequest(
      id: parseInt(json['id']),
      publicRef: (json['public_ref'] ?? '').toString(),
      requestId: parseInt(json['request_id']),
      paymentId: json['payment_id'] != null ? parseInt(json['payment_id']) : null,
      importo: parseImporto(json['importo']),
      stato: (json['stato'] ?? 'in_attesa_pagamento').toString(),
      statoLabel: json['stato_label']?.toString(),
      bankSnapshot: BankTransferSnapshot.fromJson(
        snapRaw is Map<String, dynamic> ? snapRaw : null,
      ),
      causale: (json['causale'] ?? '').toString(),
      contabileDocumentId: json['contabile_document_id'] != null
          ? parseInt(json['contabile_document_id'])
          : null,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
    );
  }

  bool get isAwaitingPayment => stato == 'in_attesa_pagamento';
  bool get isContabileInVerifica => stato == 'contabile_in_verifica';
  bool get isPartial => stato == 'pagamento_parziale';
  bool get isConfirmed => stato == 'pagamento_confermato';
  bool get isCancelled => stato == 'annullata';
  bool get canUploadContabile =>
      isAwaitingPayment || isContabileInVerifica || isPartial;

  /// Chiave l10n APP per lo stato (usare con AppLocalizations.translate).
  String get statoL10nKey {
    switch (stato) {
      case 'in_attesa_pagamento':
        return 'bankTransferStatusAwaiting';
      case 'contabile_in_verifica':
        return 'bankTransferStatusContabileReview';
      case 'pagamento_parziale':
        return 'bankTransferStatusPartial';
      case 'pagamento_confermato':
        return 'bankTransferStatusConfirmed';
      case 'annullata':
        return 'bankTransferStatusCancelled';
      default:
        return 'bankTransferStatusAwaiting';
    }
  }

  /// Fallback IT (preferire [statoL10nKey] in UI).
  String get statoReadable {
    if (statoLabel != null && statoLabel!.isNotEmpty) return statoLabel!;
    switch (stato) {
      case 'in_attesa_pagamento':
        return 'In attesa di pagamento';
      case 'contabile_in_verifica':
        return 'Contabile ricevuta – In verifica';
      case 'pagamento_parziale':
        return 'Pagamento parziale';
      case 'pagamento_confermato':
        return 'Pagamento confermato';
      case 'annullata':
        return 'Annullata';
      default:
        return stato;
    }
  }
}
