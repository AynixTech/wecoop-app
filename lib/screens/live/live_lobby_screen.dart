import 'package:flutter/material.dart';
import 'package:wecoop_app/services/live_service.dart';
import 'package:wecoop_app/theme/app_colors.dart';

/// Lobby pubblica WeCoop Live (pacchetto B).
/// Room A/V nativa LiveKit arriva in fase successiva; qui ingresso + waiting.
class LiveLobbyScreen extends StatefulWidget {
  final String slug;
  final String invite;

  const LiveLobbyScreen({
    super.key,
    required this.slug,
    this.invite = '',
  });

  @override
  State<LiveLobbyScreen> createState() => _LiveLobbyScreenState();
}

class _LiveLobbyScreenState extends State<LiveLobbyScreen> {
  final _live = LiveService();
  final _nameCtrl = TextEditingController();

  LivePublicMeta? _meta;
  String? _error;
  bool _loading = true;
  bool _joining = false;
  bool _privacy = false;
  bool _audioTr = false;
  String _language = 'it';
  String? _waitingMsg;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final meta = await _live.publicMeta(widget.slug, widget.invite);
      setState(() {
        _meta = meta;
        if (meta.languages.isNotEmpty) {
          _language = meta.languages.first['code']?.toString() ?? 'it';
        }
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _join() async {
    if (!_privacy) {
      setState(() => _error = 'Devi accettare l’informativa privacy.');
      return;
    }
    if (_nameCtrl.text.trim().length < 2) {
      setState(() => _error = 'Inserisci un nome.');
      return;
    }
    setState(() {
      _joining = true;
      _error = null;
    });
    try {
      final res = await _live.join(
        slug: widget.slug,
        invite: widget.invite,
        displayName: _nameCtrl.text.trim(),
        language: _language,
        privacyAccepted: true,
        audioTranslation: _audioTr,
      );
      final waiting =
          (res['participant'] as Map?)?['waiting_status']?.toString() == 'waiting';
      setState(() {
        _joining = false;
        _waitingMsg = waiting
            ? 'Sei in waiting room. Lo staff WeCoop ti ammetterà a breve.\n'
                'La room video completa arriverà con il prossimo aggiornamento app; '
                'intanto puoi entrare anche da browser sul link ricevuto.'
            : 'Ingresso riuscito. Apri il link anche dal browser per la room video '
                'mentre completiamo LiveKit nell’app.';
      });
    } catch (e) {
      setState(() {
        _joining = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('WeCoop Live'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (_error != null)
                  Container(
                    padding: const EdgeInsets.all(12),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEF2F2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(_error!, style: const TextStyle(color: Color(0xFF991B1B))),
                  ),
                if (_meta != null) ...[
                  Text(
                    _meta!.title,
                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Posti: ${_meta!.seatsLeft}/${_meta!.maxParticipants} · ${_meta!.status}',
                    style: const TextStyle(color: Color(0xFF64748B)),
                  ),
                  const SizedBox(height: 16),
                  if (_waitingMsg != null)
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFFECFDF5),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(_waitingMsg!),
                    )
                  else ...[
                    TextField(
                      controller: _nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Nome visualizzato',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      value: _language,
                      decoration: const InputDecoration(
                        labelText: 'Lingua',
                        border: OutlineInputBorder(),
                      ),
                      items: _meta!.languages
                          .map(
                            (l) => DropdownMenuItem(
                              value: l['code']?.toString() ?? 'it',
                              child: Text(l['label']?.toString() ?? ''),
                            ),
                          )
                          .toList(),
                      onChanged: (v) => setState(() => _language = v ?? 'it'),
                    ),
                    if (_meta!.audioTranslationAllowed)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _audioTr,
                        onChanged: (v) => setState(() => _audioTr = v ?? false),
                        title: const Text(
                          'Traduzione audio (cuffia) — opzionale',
                          style: TextStyle(fontSize: 14),
                        ),
                      ),
                    const SizedBox(height: 8),
                    Text(
                      _meta!.privacyNotice,
                      style: const TextStyle(fontSize: 12, color: Color(0xFF475569)),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _privacy,
                      onChanged: (v) => setState(() => _privacy = v ?? false),
                      title: const Text(
                        'Accetto l’informativa privacy (WeCoop APS)',
                        style: TextStyle(fontSize: 14),
                      ),
                    ),
                    const SizedBox(height: 8),
                    FilledButton(
                      onPressed: _joining ? null : _join,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        minimumSize: const Size.fromHeight(48),
                      ),
                      child: Text(_joining ? 'Ingresso…' : 'Entra'),
                    ),
                  ],
                ],
              ],
            ),
    );
  }
}
