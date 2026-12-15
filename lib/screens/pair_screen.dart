import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../api/api_client.dart';
import '../edition.dart';
import '../state/app_state.dart';
import '../theme.dart';

class PairScreen extends StatefulWidget {
  const PairScreen({super.key});

  @override
  State<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends State<PairScreen> {
  final _host = TextEditingController();
  final _code = TextEditingController();
  final _name = TextEditingController(text: Edition.deviceName);
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final base = context.read<AppState>().api.baseUrl;
    _host.text = base != null
        ? base.replaceFirst('http://', '')
        : Edition.defaultHost;
  }

  @override
  void dispose() {
    _host.dispose();
    _code.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_host.text.trim().isEmpty || _code.text.trim().isEmpty) {
      setState(() => _error = 'Completa la dirección y el código');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<AppState>().pair(
        _host.text,
        _code.text,
        _name.text.trim().isEmpty ? Edition.deviceName : _name.text,
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: PhotoBackground(
        imagePath: context.watch<AppState>().backgroundPhotoPath,
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 76,
                        height: 76,
                        decoration: BoxDecoration(
                          color: context.appAccent.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                            color: context.appAccent.withValues(alpha: 0.5),
                          ),
                        ),
                        child: Icon(
                          LucideIcons.doorOpen,
                          size: 40,
                          color: context.appAccentSoft,
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    const Text(
                      'Portal',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Tu biblioteca privada, en tu propio servidor',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: kSand),
                    ),
                    const SizedBox(height: 18),
                    const Text(
                      'Escribe la dirección de tu servidor y el código de\n'
                      'vinculación que genera el servidor.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: kMuted, fontSize: 13),
                    ),
                    const SizedBox(height: 24),
                    TextField(
                      controller: _host,
                      keyboardType: TextInputType.url,
                      decoration: const InputDecoration(
                        labelText: 'Dirección del servidor',
                        hintText: '192.168.1.20:8000',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _code,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        labelText: 'Código de emparejamiento',
                        hintText: 'XXXX-XXXX',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _name,
                      decoration: const InputDecoration(
                        labelText: 'Nombre de este dispositivo',
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: _busy
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Emparejar'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
