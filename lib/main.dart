import 'dart:async';
import 'dart:convert';
import 'package:another_telephony/telephony.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const TizginApp());

class TizginApp extends StatelessWidget {
  const TizginApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Тизгин',
        theme: ThemeData(colorSchemeSeed: Colors.green, useMaterial3: true),
        home: const Home(),
      );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final tel = Telephony.instance;
  final map = MapController();
  final phoneC = TextEditingController();
  final aiC = TextEditingController(text: '192.168.1.50:11434'); // IP:порт локального ИИ (Ollama)
  final modelC = TextEditingController(text: 'llama3.2');

  bool tracker = false; // false = хозяин (ищет), true = трекер на животном
  double own = 0; // метры, которые прошёл ЭТОТ телефон
  Position? last;
  StreamSubscription<Position>? sub;

  LatLng? pos; // показываемая точка
  double shownMeters = 0;
  double speed = 0;
  DateTime? time;
  String aiText = '';
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _load();
    _init();
  }

  @override
  void dispose() {
    sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    phoneC.text = p.getString('phone') ?? '';
    aiC.text = p.getString('ai') ?? aiC.text;
    modelC.text = p.getString('model') ?? modelC.text;
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('phone', phoneC.text.trim());
    await p.setString('ai', aiC.text.trim());
    await p.setString('model', modelC.text.trim());
  }

  Future<void> _init() async {
    await tel.requestPhoneAndSmsPermissions;
    await Geolocator.requestPermission();
    tel.listenIncomingSms(onNewMessage: _onSms, listenInBackground: false);
    sub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high, distanceFilter: 5),
    ).listen((p) {
      if (p.accuracy > 30) return; // отбрасываем неточные точки
      if (last != null) {
        own += Geolocator.distanceBetween(
            last!.latitude, last!.longitude, p.latitude, p.longitude);
      }
      last = p;
      if (tracker) {
        _show(LatLng(p.latitude, p.longitude), own, p.speed);
      }
    });
  }

  void _show(LatLng p, double m, double v) {
    setState(() {
      pos = p;
      shownMeters = m;
      speed = v;
      time = DateTime.now();
    });
    try {
      map.move(p, 15);
    } catch (_) {}
  }

  // Приём SMS: трекер отвечает на «TIZGIN?», хозяин разбирает ответ.
  void _onSms(SmsMessage m) {
    final body = (m.body ?? '').trim();
    if (tracker && body.toUpperCase().startsWith('TIZGIN?')) {
      final l = last;
      final reply = l == null
          ? 'TIZGIN NOFIX'
          : 'TIZGIN ${l.latitude.toStringAsFixed(6)},${l.longitude.toStringAsFixed(6)};'
              '${own.toStringAsFixed(0)};${l.speed.toStringAsFixed(1)}';
      if (m.address != null) tel.sendSms(to: m.address!, message: reply);
    } else if (!tracker && body.startsWith('TIZGIN ')) {
      if (body.contains('NOFIX')) return _msg('У трекера пока нет GPS');
      try {
        final parts = body.substring(7).split(';');
        final ll = parts[0].split(',');
        _show(LatLng(double.parse(ll[0]), double.parse(ll[1])),
            double.parse(parts[1]), double.parse(parts[2]));
      } catch (_) {
        _msg('Не удалось разобрать ответ: $body');
      }
    }
  }

  Future<void> _search() async {
    await _save();
    final n = phoneC.text.trim();
    if (n.isEmpty) return _msg('Введите номер SIM-карты трекера');
    await tel.sendSms(to: n, message: 'TIZGIN?');
    _msg('Запрос отправлен, ждите ответное SMS...');
  }

  Future<void> _askAi() async {
    await _save();
    setState(() {
      busy = true;
      aiText = '';
    });
    final prompt =
        'Ты помощник пастуха. Данные трекера на животном: пройдено ${shownMeters.toStringAsFixed(0)} м, '
        'скорость ${speed.toStringAsFixed(1)} м/с, координаты ${pos?.latitude}, ${pos?.longitude}, '
        'время ${time ?? "неизвестно"}. Кратко (3 предложения) оцени активность и скажи, нужно ли проверить животное.';
    try {
      final r = await http
          .post(
            Uri.parse('http://${aiC.text.trim()}/api/generate'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(
                {'model': modelC.text.trim(), 'prompt': prompt, 'stream': false}),
          )
          .timeout(const Duration(seconds: 60));
      aiText = jsonDecode(utf8.decode(r.bodyBytes))['response'] ?? r.body;
    } catch (e) {
      aiText = 'Нет связи с ИИ: $e';
    }
    if (mounted) setState(() => busy = false);
  }

  void _msg(String s) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final moving = speed > 0.5;
    return Scaffold(
      appBar: AppBar(title: const Text('Тизгин — трекер животных')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Хозяин'), icon: Icon(Icons.search)),
              ButtonSegment(value: true, label: Text('Трекер'), icon: Icon(Icons.pets)),
            ],
            selected: {tracker},
            onSelectionChanged: (s) => setState(() {
              tracker = s.first;
              pos = null;
              shownMeters = 0;
            }),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 260,
            child: FlutterMap(
              mapController: map,
              options: const MapOptions(
                  initialCenter: LatLng(41.43, 75.99), initialZoom: 12),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.tizgin',
                ),
                if (pos != null)
                  MarkerLayer(markers: [
                    Marker(
                      point: pos!,
                      width: 40,
                      height: 40,
                      child: const Icon(Icons.location_on, color: Colors.red, size: 40),
                    ),
                  ]),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              title: Text('Пройдено: ${shownMeters.toStringAsFixed(0)} м'),
              subtitle: Text(pos == null
                  ? 'Нет данных'
                  : '${pos!.latitude.toStringAsFixed(5)}, ${pos!.longitude.toStringAsFixed(5)}\n'
                      'Сейчас: ${moving ? "едет / идёт" : "стоит"} (${(speed * 3.6).toStringAsFixed(1)} км/ч)\n'
                      'Обновлено: ${time.toString().substring(11, 19)}'),
              isThreeLine: pos != null,
            ),
          ),
          if (!tracker) ...[
            TextField(
              controller: phoneC,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                  labelText: 'Номер SIM трекера (+996...)', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
                onPressed: _search,
                icon: const Icon(Icons.search),
                label: const Text('Искать')),
          ] else
            const Padding(
              padding: EdgeInsets.all(8),
              child: Text(
                  'Режим трекера: держите приложение открытым. На SMS «TIZGIN?» телефон ответит координатами и метрами.'),
            ),
          const Divider(height: 24),
          TextField(
            controller: aiC,
            decoration: const InputDecoration(
                labelText: 'IP:порт локального ИИ (например 192.168.1.50:11434)',
                border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: modelC,
            decoration: const InputDecoration(
                labelText: 'Модель ИИ', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            onPressed: busy || pos == null ? null : _askAi,
            icon: const Icon(Icons.smart_toy),
            label: Text(busy ? 'ИИ думает...' : 'Спросить ИИ'),
          ),
          if (aiText.isNotEmpty)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(aiText)),
        ],
      ),
    );
  }
}
