import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:wecoop_app/utils/app_logger.dart';
import '../../theme/theme.dart';
import 'package:flutter_stripe/flutter_stripe.dart' hide Card;
import '../../models/pagamento_model.dart';
import '../../models/bank_transfer_model.dart';
import '../../services/pagamento_service.dart';
import '../../services/app_localizations.dart';
import '../../services/push_notification_service.dart';
import '../../services/error_reporter.dart';
import '../../config/stripe_config.dart';
import '../../config/wecoop_org.dart';
import '../../utils/service_request_labels.dart';

class PagamentoScreen extends StatefulWidget {
  final int paymentId;
  final int? richiestaId; // Opzionale: se passi la richiesta invece del payment

  const PagamentoScreen({
    super.key,
    this.paymentId = 0,
    this.richiestaId,
  });

  @override
  State<PagamentoScreen> createState() => _PagamentoScreenState();
}

class _PagamentoScreenState extends State<PagamentoScreen> {
  Pagamento? _pagamento;
  bool _isLoading = true;
  String? _errorMessage;
  bool _isStripeLoadingDialogVisible = false;
  bool _isPaying = false;
  /// Stripe ha addebitato ma la conferma BE non è ancora andata a buon fine.
  bool _chargePendingConfirm = false;
  String? _pendingConfirmTransactionId;
  bool _uploadingContabile = false;

  @override
  void initState() {
    super.initState();
    AppLogger.d('🚀 [PagamentoScreen] initState - paymentId: ${widget.paymentId}, richiestaId: ${widget.richiestaId}');
    _loadPagamento();
  }

  @override
  void dispose() {
    _dismissStripeLoadingDialog(force: true);
    super.dispose();
  }

  void _dismissStripeLoadingDialog({bool force = false}) {
    if (!_isStripeLoadingDialogVisible && !force) return;
    _isStripeLoadingDialogVisible = false;
    try {
      final nav = Navigator.maybeOf(context, rootNavigator: true);
      if (nav != null && nav.canPop()) {
        nav.pop();
      }
    } catch (_) {
      // dispose / unmounted: ignore
    }
  }

  Future<void> _loadPagamento() async {
    AppLogger.d('📱 [PagamentoScreen] Caricamento pagamento...');
    AppLogger.d('📱 [PagamentoScreen] paymentId: ${widget.paymentId}, richiestaId: ${widget.richiestaId}');
    
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      Pagamento? pagamento;

      if (widget.richiestaId != null) {
        AppLogger.d('📱 [PagamentoScreen] Carico tramite richiestaId: ${widget.richiestaId}');
        // Carica pagamento tramite richiesta_id
        pagamento = await PagamentoService.getPagamentoPerRichiesta(
          widget.richiestaId!,
        );
      } else if (widget.paymentId > 0) {
        AppLogger.d('📱 [PagamentoScreen] Carico tramite paymentId: ${widget.paymentId}');
        // Carica pagamento tramite payment_id
        pagamento = await PagamentoService.getPagamento(widget.paymentId);
      } else {
        AppLogger.d('⚠️ [PagamentoScreen] Né paymentId né richiestaId forniti!');
        ErrorReporter.instance.reportPayment(
          message: 'Schermata pagamento aperta senza paymentId né richiestaId',
          step: 'load',
        );
      }

      if (!mounted) return;

      if (pagamento == null) {
        AppLogger.d('❌ [PagamentoScreen] Pagamento non trovato o non esiste');
        
        String errorMsg;
        final l10n = AppLocalizations.of(context);
        if (widget.richiestaId != null) {
          errorMsg = (l10n?.translate('paymentNotRequired') ??
                  'Nessun pagamento richiesto per questa richiesta.\n\nRichiesta ID: {id}')
              .replaceAll('{id}', '${widget.richiestaId}');
        } else {
          errorMsg = l10n?.translate('paymentNotFoundDetail') ??
              (l10n?.paymentNotFound ?? 'Pagamento non trovato');
          // paymentId esplicito ma record assente → possibile blocco pratica.
          if (widget.paymentId > 0) {
            ErrorReporter.instance.reportPayment(
              message: 'Pagamento non trovato in schermata (id=${widget.paymentId})',
              paymentId: widget.paymentId,
              step: 'load_ui',
            );
          }
        }
        
        setState(() {
          _errorMessage = errorMsg;
          _isLoading = false;
        });
        return;
      }

      AppLogger.d('✅ [PagamentoScreen] Pagamento caricato: ID ${pagamento.id}, €${pagamento.importo}, Stato: ${pagamento.stato}');
      
      setState(() {
        _pagamento = pagamento;
        _isLoading = false;
      });
    } catch (e) {
      AppLogger.d('❌ [PagamentoScreen] Errore caricamento: $e');
      ErrorReporter.instance.reportPayment(
        message: 'Errore caricamento schermata pagamento',
        paymentId: widget.paymentId > 0 ? widget.paymentId : null,
        richiestaId: widget.richiestaId,
        step: 'load_ui',
        detail: e,
      );
      if (!mounted) return;
      setState(() {
        _errorMessage = AppLocalizations.of(context)?.translate('paymentLoadError') ??
            'Errore durante il caricamento del pagamento';
        _isLoading = false;
      });
    }
  }

  Future<void> _ensureStripeReady() async {
    // Se gia' configurato (via dart-define o fetch precedente), non fare nulla.
    if (StripeConfig.isConfigured) return;

    final key = await PagamentoService.getStripePublishableKey();
    if (key == null || key.isEmpty) {
      AppLogger.d('⚠️ [PagamentoScreen] Publishable key non disponibile dal backend');
      return;
    }

    StripeConfig.runtimePublishableKey = key;
    try {
      Stripe.publishableKey = key;
      Stripe.merchantIdentifier = StripeConfig.merchantIdentifier;
      Stripe.urlScheme = StripeConfig.urlScheme;
      await Stripe.instance.applySettings();
      AppLogger.d('✅ [PagamentoScreen] Stripe inizializzato da backend (${StripeConfig.isTestMode ? "TEST" : "LIVE"})');
    } catch (e) {
      AppLogger.d('❌ [PagamentoScreen] Errore applySettings Stripe: $e');
      ErrorReporter.instance.reportPayment(
        message: 'Stripe applySettings fallito',
        paymentId: _pagamento?.id ?? (widget.paymentId > 0 ? widget.paymentId : null),
        step: 'stripe_init',
        detail: e,
      );
    }
  }

  Future<Map<String, dynamic>> _confirmWithRetry({
    required int paymentId,
    required String transactionId,
  }) async {
    Map<String, dynamic> result = {'success': false};
    for (var attempt = 1; attempt <= 3; attempt++) {
      result = await PagamentoService.confermaPagamento(
        paymentId: paymentId,
        metodoPagamento: 'stripe',
        transactionId: transactionId,
        note: 'Pagato tramite Stripe in-app',
      );
      if (result['success'] == true) return result;
      if (attempt < 3) {
        await Future<void>.delayed(Duration(seconds: attempt));
      }
    }
    return result;
  }

  Future<void> _handleStripePayment() async {
    AppLogger.d('💳 [PagamentoScreen] Inizio processo pagamento Stripe');

    if (_isPaying || _chargePendingConfirm) return;

    final pagamento = _pagamento;
    if (pagamento == null) {
      AppLogger.d('❌ [PagamentoScreen] Pagamento null, impossibile procedere');
      return;
    }

    AppLogger.d(
      '💳 [PagamentoScreen] Pagamento: ID ${pagamento.id}, Importo €${pagamento.importo}, Stato: ${pagamento.stato}',
    );

    setState(() => _isPaying = true);

    try {
      // Assicura che Stripe sia inizializzato usando la chiave del backend
      await _ensureStripeReady();
      if (!mounted) return;

      if (!StripeConfig.isConfigured) {
        AppLogger.d('❌ [PagamentoScreen] Stripe non configurato');
        ErrorReporter.instance.reportPayment(
          message: 'Stripe non configurato: pagamento carta bloccato',
          paymentId: pagamento.id,
          step: 'stripe_unavailable',
        );
        _showErrorDialog(
          AppLocalizations.of(context)!.translate('stripeUnavailable'),
        );
        return;
      }

      AppLogger.d('✅ [PagamentoScreen] Stripe configurato correttamente');

      showDialog(
        context: context,
        useRootNavigator: true,
        barrierDismissible: false,
        builder: (context) => const Center(
          child: CircularProgressIndicator(),
        ),
      );
      _isStripeLoadingDialogVisible = true;

      AppLogger.d('🔄 Creo Payment Intent per €${pagamento.importo}...');

      final intent = await PagamentoService.creaStripePaymentIntent(
        paymentId: pagamento.id,
      );

      AppLogger.d(
        '✅ Client Secret ricevuto: ${intent.clientSecret != null ? "OK" : "NULL"}',
      );

      if (!mounted) return;
      _dismissStripeLoadingDialog();
      await Future<void>.delayed(const Duration(milliseconds: 220));
      if (!mounted) return;

      final clientSecret = intent.clientSecret;
      if (clientSecret == null || clientSecret.isEmpty) {
        final l10n = AppLocalizations.of(context);
        final codeKey = PagamentoService.bankTransferErrorL10nKey(
          intent.errorCode,
        );
        _showErrorDialog(
          (codeKey != null ? l10n?.translate(codeKey) : null) ??
              l10n!.translate('paymentCreateFailed'),
        );
        return;
      }

      AppLogger.d('🔄 Inizializzo Payment Sheet...');

      await Stripe.instance.initPaymentSheet(
        paymentSheetParameters: SetupPaymentSheetParameters(
          paymentIntentClientSecret: clientSecret,
          merchantDisplayName: 'WECOOP APS',
          style: ThemeMode.system,
          appearance: const PaymentSheetAppearance(
            colors: PaymentSheetAppearanceColors(
              primary: Color(0xFF00A86B),
            ),
          ),
        ),
      );
      if (!mounted) return;

      AppLogger.d('✅ Payment Sheet inizializzato, mostro UI...');

      await Stripe.instance.presentPaymentSheet();

      AppLogger.d('✅ Pagamento Stripe completato — confermo sul backend...');

      // Mai usare client_secret come transaction_id (rompe riconciliazione).
      final transactionId = intent.paymentIntentId;
      if (transactionId == null || transactionId.isEmpty) {
        throw Exception('PaymentIntent id assente dopo Payment Sheet');
      }

      // Da qui la carta può essere addebitata: non permettere un nuovo intent.
      if (mounted) {
        setState(() {
          _chargePendingConfirm = true;
          _pendingConfirmTransactionId = transactionId;
        });
      } else {
        _chargePendingConfirm = true;
        _pendingConfirmTransactionId = transactionId;
      }

      var result = await _confirmWithRetry(
        paymentId: pagamento.id,
        transactionId: transactionId,
      );

      if (!mounted) return;

      if (result['success'] != true) {
        // Webhook / race: ricarica stato prima di dichiarare fallimento.
        await _loadPagamento();
        if (!mounted) return;
        if (_pagamento?.isPaid == true) {
          result = {'success': true};
        }
      }

      if (result['success'] == true) {
        if (mounted) {
          setState(() {
            _chargePendingConfirm = false;
            _pendingConfirmTransactionId = null;
          });
        }
        await PushNotificationService().syncTokenWithBackend();
        if (!mounted) return;

        await _loadPagamento();
        if (!mounted) return;

        final amount = (_pagamento ?? pagamento).importo.toStringAsFixed(2);
        _showSuccessDialog(
          AppLocalizations.of(context)!.translate('paymentCompletedTitle'),
          AppLocalizations.of(context)!
              .translate('paymentCompletedBody')
              .replaceAll('{amount}', amount),
        );
      } else {
        ErrorReporter.instance.reportPayment(
          message:
              'Pagamento Stripe OK ma conferma backend fallita — pratica potenzialmente bloccata',
          paymentId: pagamento.id,
          step: 'confirm_after_charge',
          detail: result['message']?.toString() ?? 'unknown',
        );
        _showErrorDialog(
          AppLocalizations.of(context)!.translate('paymentConfirmAfterChargeError'),
        );
      }
    } on StripeException catch (e) {
      AppLogger.d('❌ StripeException: ${e.error.code} - ${e.error.message}');
      if (!mounted) return;
      _dismissStripeLoadingDialog();

      if (e.error.code == FailureCode.Canceled) {
        AppLogger.d('ℹ️ Utente ha annullato il pagamento');
        return;
      }

      ErrorReporter.instance.reportPayment(
        message: 'StripeException: ${e.error.code}',
        paymentId: pagamento.id,
        step: 'stripe_sheet',
        detail: e.error.localizedMessage ?? e.error.message ?? e.toString(),
      );
      _showErrorDialog(
        AppLocalizations.of(context)!
            .translate('stripeErrorPrefix')
            .replaceAll('{detail}', '${e.error.localizedMessage ?? e.error.message}'),
      );
    } catch (e) {
      AppLogger.d('❌ Errore generico: $e');
      ErrorReporter.instance.reportPayment(
        message: 'Errore inatteso durante pagamento Stripe',
        paymentId: pagamento.id,
        step: 'stripe_flow',
        detail: e,
      );
      if (!mounted) return;
      _dismissStripeLoadingDialog();
      _showErrorDialog(
        AppLocalizations.of(context)!
            .translate('unexpectedErrorPrefix')
            .replaceAll('{detail}', '$e'),
      );
    } finally {
      if (mounted) {
        setState(() => _isPaying = false);
      } else {
        _isPaying = false;
      }
    }
  }

  void _showErrorDialog(String message) {
    if (!mounted) return;
    final l10n = AppLocalizations.of(context)!;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.error, color: AppColors.error),
            const SizedBox(width: 8),
            Text(l10n.error),
          ],
        ),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.ok),
          ),
        ],
      ),
    );
  }

  void _showSuccessDialog(String title, String message) {
    if (!mounted) return;
    // PagamentoScreen vive sul nested navigator del tab Calendar; showDialog
    // di default usa il root. Due pop consecutivi sul context del dialog
    // chiudevano il dialog e poi una route del root (es. MainScreen) → schermo nero.
    final pageNavigator = Navigator.of(context);
    showDialog(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.check_circle, color: AppColors.secondary, size: 32),
            const SizedBox(width: 12),
            Expanded(child: Text(title)),
          ],
        ),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop(); // Chiudi dialog (root)
              if (pageNavigator.canPop()) {
                pageNavigator.pop(); // Torna indietro sul navigator della pagina
              }
            },
            child: Text(AppLocalizations.of(dialogContext)!.ok),
          ),
        ],
      ),
    );
  }

  String _legal(String key) {
    return AppLocalizations.of(context)!.translate(key);
  }

  String _getServizioLabelTradotto(String? servizio, {String? servizioLabel}) {
    final l10n = AppLocalizations.of(context);
    if (servizioLabel != null && servizioLabel.trim().isNotEmpty) {
      return servizioLabel.trim();
    }
    if (l10n == null) return servizio ?? '';
    return ServiceRequestLabels.servizio(l10n, servizio);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.payment),
        elevation: 0,
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _errorMessage != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.error_outline,
                          size: 64,
                          color: AppColors.error,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          _errorMessage!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 16),
                        ),
                        const SizedBox(height: 24),
                        ElevatedButton(
                          onPressed: _loadPagamento,
                          child: Text(AppLocalizations.of(context)!.retry),
                        ),
                      ],
                    ),
                  ),
                )
              : _pagamento == null
                  ? Center(child: Text(AppLocalizations.of(context)!.paymentNotFound))
                  : SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Header colorato
                          Container(
                            padding: const EdgeInsets.all(24),
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  Theme.of(context).primaryColor,
                                  Theme.of(context).primaryColor.withOpacity(0.7),
                                ],
                              ),
                            ),
                            child: Column(
                              children: [
                                const Icon(
                                  Icons.payment,
                                  size: 48,
                                  color: Colors.white,
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  '€${_pagamento!.importo.toStringAsFixed(2)}',
                                  style: const TextStyle(
                                    fontSize: 48,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  _legal('finalPriceVatIncluded'),
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _getStatoBadgeColor(_pagamento!.stato),
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        _getStatoIcon(_pagamento!.stato),
                                        size: 16,
                                        color: Colors.white,
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        _pagamento!.statoReadable(context),
                                        style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),

                          // Dettagli pagamento
                          Padding(
                            padding: const EdgeInsets.all(16.0),
                            child: Card(
                              child: Padding(
                                padding: const EdgeInsets.all(16.0),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      AppLocalizations.of(context)!.paymentDetails,
                                      style: const TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const Divider(),
                                    _buildDetailRow(
                                      AppLocalizations.of(context)!.paymentService,
                                      _getServizioLabelTradotto(
                                        _pagamento!.servizio,
                                        servizioLabel: _pagamento!.servizioLabel,
                                      ),
                                    ),
                                    _buildDetailRow(
                                      AppLocalizations.of(context)!.paymentFileNumber,
                                      _pagamento!.numeroPratica ?? 'N/A',
                                    ),
                                    _buildDetailRow(
                                      AppLocalizations.of(context)!.paymentCreatedDate,
                                      _formatDate(_pagamento!.createdAt),
                                    ),
                                    _buildDetailRow(
                                      _legal('paymentInvoiceEntity'),
                                      WecoopOrg.paymentFooterCf,
                                    ),
                                    if (_pagamento!.paidAt != null)
                                      _buildDetailRow(
                                        AppLocalizations.of(context)!.paymentPaidDate,
                                        _formatDate(_pagamento!.paidAt!),
                                      ),
                                    if (_pagamento!.metodoPagamento != null)
                                      _buildDetailRow(
                                        AppLocalizations.of(context)!.paymentMethod,
                                        _pagamento!.metodoPagamento!.toUpperCase(),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),

                          // Pulsanti pagamento (solo se pending)
                          if (_pagamento!.isPending)
                            Padding(
                              padding: const EdgeInsets.all(16.0),
                              child: Card(
                                color: const Color(0xFFF7F4EA),
                                child: Padding(
                                  padding: const EdgeInsets.all(16.0),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _legal('paymentLegalNoticeTitle'),
                                        style: const TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        _legal('paymentLegalNoticeBody'),
                                        style: const TextStyle(height: 1.4),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),

                            if (_pagamento!.isPending)
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16.0),
                                child: Text(
                                  _legal('paymentVatConfirm'),
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                              ),

                            // Bonifico: coordinate + upload contabile
                            if (_pagamento!.isPending &&
                                _pagamento!.isBankTransfer &&
                                _pagamento!.bankTransfer != null)
                              Padding(
                                padding: const EdgeInsets.all(16.0),
                                child: _buildBankTransferPanel(
                                  _pagamento!.bankTransfer!,
                                ),
                              ),

                            // Pulsanti pagamento Stripe (solo se pending, non bonifico, non charge-pending)
                            if (_pagamento!.isPending &&
                                !_chargePendingConfirm &&
                                !_pagamento!.isBankTransfer)
                              Padding(
                                padding: const EdgeInsets.all(16.0),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    AppLocalizations.of(context)!.choosePaymentMethod,
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(height: 16),

                                  // Stripe
                                  _buildPaymentButton(
                                    icon: Icons.credit_card,
                                    label: AppLocalizations.of(context)!.payWithCard,
                                    subtitle: _legal('stripeConnectedToWecoop'),
                                    color: const Color(0xFF635BFF),
                                    onTap: (_isPaying || _chargePendingConfirm)
                                        ? null
                                        : _handleStripePayment,
                                  ),
                                ],
                              ),
                            ),

                            if (_chargePendingConfirm &&
                                _pagamento != null &&
                                !_pagamento!.isPaid)
                              Padding(
                                padding: const EdgeInsets.all(16.0),
                                child: Card(
                                  color: Colors.orange.shade50,
                                  child: Padding(
                                    padding: const EdgeInsets.all(16.0),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Text(
                                          AppLocalizations.of(context)!
                                              .translate(
                                            'paymentConfirmAfterChargeError',
                                          ),
                                          style: const TextStyle(height: 1.4),
                                        ),
                                        const SizedBox(height: 12),
                                        ElevatedButton(
                                          onPressed: _isPaying
                                              ? null
                                              : () async {
                                                  setState(
                                                    () => _isPaying = true,
                                                  );
                                                  try {
                                                    final tx =
                                                        _pendingConfirmTransactionId;
                                                    final payId =
                                                        _pagamento?.id;
                                                    if (tx != null &&
                                                        payId != null) {
                                                      final result =
                                                          await _confirmWithRetry(
                                                        paymentId: payId,
                                                        transactionId: tx,
                                                      );
                                                      if (!mounted) return;
                                                      if (result['success'] ==
                                                          true) {
                                                        setState(() {
                                                          _chargePendingConfirm =
                                                              false;
                                                          _pendingConfirmTransactionId =
                                                              null;
                                                        });
                                                      }
                                                    }
                                                    await _loadPagamento();
                                                    if (!mounted) return;
                                                    if (_pagamento?.isPaid ==
                                                        true) {
                                                      setState(() {
                                                        _chargePendingConfirm =
                                                            false;
                                                        _pendingConfirmTransactionId =
                                                            null;
                                                      });
                                                      final amount = _pagamento!
                                                          .importo
                                                          .toStringAsFixed(2);
                                                      _showSuccessDialog(
                                                        AppLocalizations.of(
                                                                context)!
                                                            .translate(
                                                          'paymentCompletedTitle',
                                                        ),
                                                        AppLocalizations.of(
                                                                context)!
                                                            .translate(
                                                          'paymentCompletedBody',
                                                        ).replaceAll(
                                                          '{amount}',
                                                          amount,
                                                        ),
                                                      );
                                                    }
                                                  } finally {
                                                    if (mounted) {
                                                      setState(
                                                        () =>
                                                            _isPaying = false,
                                                      );
                                                    }
                                                  }
                                                },
                                          child: Text(
                                            AppLocalizations.of(context)!
                                                .translate(
                                              'paymentRetryConfirm',
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),

                          // Messaggio se già pagato
                          if (_pagamento!.isPaid)
                            Padding(
                              padding: const EdgeInsets.all(16.0),
                              child: Card(
                                color: AppColors.secondary,
                                child: Padding(
                                  padding: const EdgeInsets.all(16.0),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.check_circle,
                                        color: Colors.white,
                                        size: 32,
                                      ),
                                      const SizedBox(width: 16),
                                      Expanded(
                                        child: Text(
                                          AppLocalizations.of(context)!.paymentCompletedSuccess,
                                          style: const TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),

                          const SizedBox(height: 32),
                        ],
                      ),
                    ),
    );
  }

  Widget _buildDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.grey,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  String _bankTransferStatusLabel(BankTransferRequest bt) {
    final l10n = AppLocalizations.of(context);
    return l10n?.translate(bt.statoL10nKey) ?? bt.statoReadable;
  }

  Widget _buildBankTransferPanel(BankTransferRequest bt) {
    final snap = bt.bankSnapshot;
    final l10n = AppLocalizations.of(context);
    final t = (String key) => l10n?.translate(key) ?? key;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('bankTransferTitle'),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              t('bankTransferStatusLabel')
                  .replaceAll('{status}', _bankTransferStatusLabel(bt)),
              style: TextStyle(
                color: Colors.grey.shade800,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              t('bankTransferAmountDue')
                  .replaceAll('{amount}', bt.importo.toStringAsFixed(2)),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 16),
            Text(
              t('bankCoordinates'),
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            _buildDetailRow(t('bankTransferBeneficiary'), snap.beneficiario),
            _buildDetailRow(t('bankTransferBank'), snap.istituto),
            _buildCopyRow('IBAN', snap.iban),
            _buildDetailRow(t('bankTransferBic'), snap.bic),
            _buildCopyRow(t('bankTransferPurpose'), bt.causale),
            const SizedBox(height: 12),
            Text(
              t('bankTransferInstructions'),
              style: TextStyle(height: 1.4, color: Colors.grey.shade700),
            ),
            if (bt.contabileDocumentId != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.teal.shade50,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(t('bankTransferContabileUploaded')),
              ),
            ],
            if (bt.canUploadContabile) ...[
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: _uploadingContabile
                    ? null
                    : () => _uploadContabile(bt),
                icon: _uploadingContabile
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.upload_file),
                label: Text(
                  bt.contabileDocumentId != null
                      ? t('bankTransferReplaceContabile')
                      : t('bankTransferUploadContabile'),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF00897B),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCopyRow(String label, String value) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(label, style: TextStyle(color: Colors.grey.shade700)),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            tooltip: l10n?.translate('bankTransferCopy') ?? 'Copia',
            icon: const Icon(Icons.copy, size: 18),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: value));
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    (l10n?.translate('bankTransferCopied') ?? '{label} copiato')
                        .replaceAll('{label}', label),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _uploadContabile(BankTransferRequest bt) async {
    final pagamento = _pagamento;
    if (pagamento == null || _uploadingContabile) return;
    final l10n = AppLocalizations.of(context);

    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'],
      withData: false,
    );
    if (result == null || result.files.isEmpty) return;
    final path = result.files.single.path;
    if (path == null || path.isEmpty) {
      _showErrorDialog(
        l10n?.translate('bankTransferInvalidFile') ?? 'File non valido.',
      );
      return;
    }

    setState(() => _uploadingContabile = true);
    try {
      final res = await PagamentoService.uploadContabile(
        paymentId: pagamento.id,
        file: File(path),
        bankTransferRequestId: bt.id,
      );
      if (!mounted) return;
      if (res['success'] == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n?.translate('bankTransferContabileSuccess') ??
                  'Contabile caricata. Il pagamento sarà confermato dopo la verifica.',
            ),
          ),
        );
        await _loadPagamento();
      } else {
        final codeKey = PagamentoService.bankTransferErrorL10nKey(
          res['code']?.toString(),
        );
        _showErrorDialog(
          (codeKey != null ? l10n?.translate(codeKey) : null) ??
              res['message']?.toString() ??
              (l10n?.translate('bankTransferContabileError') ??
                  'Errore nel caricamento della contabile.'),
        );
      }
    } finally {
      if (mounted) setState(() => _uploadingContabile = false);
    }
  }

  Widget _buildPaymentButton({
    required IconData icon,
    required String label,
    required String subtitle,
    required Color color,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.grey.shade300),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: color.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, color: color, size: 28),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey.shade600,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios, size: 16, color: Colors.grey.shade400),
          ],
        ),
      ),
    );
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }

  Color _getStatoBadgeColor(String stato) {
    switch (stato) {
      case 'paid':
      case 'completed':
        return AppColors.secondary;
      case 'pending':
        return Colors.orange;
      case 'awaiting_payment':
        return Colors.amber;
      case 'failed':
        return AppColors.error;
      case 'cancelled':
        return Colors.grey;
      default:
        return Colors.blueGrey;
    }
  }

  IconData _getStatoIcon(String stato) {
    switch (stato) {
      case 'paid':
      case 'completed':
        return Icons.check_circle;
      case 'pending':
        return Icons.hourglass_empty;
      case 'awaiting_payment':
        return Icons.pending_actions;
      case 'failed':
        return Icons.error;
      case 'cancelled':
        return Icons.cancel;
      default:
        return Icons.info;
    }
  }
}
