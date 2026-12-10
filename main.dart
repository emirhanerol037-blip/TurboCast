import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_background/flutter_background.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() {
  runApp(const TurboCastApp());
}

class TurboCastApp extends StatelessWidget {
  const TurboCastApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TurboCast',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F172A),
        colorScheme: const ColorScheme.dark(primary: Color(0xFF38BDF8)),
      ),
      home: const TurboCastHome(),
    );
  }
}

class TurboCastHome extends StatefulWidget {
  const TurboCastHome({super.key});

  @override
  State<TurboCastHome> createState() => _TurboCastHomeState();
}

class _TurboCastHomeState extends State<TurboCastHome> {
  bool _isCasting = false;
  String _serverUrl = 'Hazır';
  HttpServer? _httpServer;
  MediaStream? _localStream;
  RTCPeerConnection? _peerConnection;
  WebSocketChannel? _activeSocket;

  Future<bool> _startForegroundService() async {
    const androidConfig = FlutterBackgroundAndroidConfig(
      notificationTitle: 'TurboCast Yayında',
      notificationText: 'Ekranınız yerel ağ üzerinden paylaşılıyor',
      notificationImportance: AndroidNotificationImportance.normal,
      notificationIcon: AndroidResource(name: 'ic_launcher', defType: 'mipmap'),
    );
    bool initialized = await FlutterBackground.initialize(androidConfig: androidConfig);
    if (initialized) {
      return await FlutterBackground.enableBackgroundExecution();
    }
    return false;
  }

  Future<void> _startBroadcast() async {
    try {
      bool granted = await Helper.requestCapturePermission();
      if (!granted) {
        setState(() {
          _serverUrl = 'Ekran paylaşım izni verilmedi';
        });
        return;
      }

      await _startForegroundService();
      await Future.delayed(const Duration(milliseconds: 300));

      final info = NetworkInfo();
      final wifiIP = await info.getWifiIP() ?? '127.0.0.1';

      _localStream = await navigator.mediaDevices.getDisplayMedia({
        'video': {
          'frameRate': {'ideal': 60, 'max': 60},
          'width': {'ideal': 1920},
          'height': {'ideal': 1080},
        },
        'audio': true,
      });

      final wsHandler = webSocketHandler((WebSocketChannel webSocket, String? protocol) {
        _activeSocket = webSocket;
        _setupWebRTC(webSocket);
      });

      final handler = Cascade()
          .add(wsHandler)
          .add((Request request) {
        return Response.ok(
          _receiverHtml,
          headers: {'Content-Type': 'text/html; charset=utf-8'},
        );
      }).handler;

      _httpServer = await shelf_io.serve(handler, InternetAddress.anyIPv4, 8080);

      setState(() {
        _isCasting = true;
        _serverUrl = 'http://$wifiIP:8080';
      });
    } catch (e) {
      setState(() {
        _serverUrl = 'Hata: $e';
      });
    }
  }

  Future<void> _setupWebRTC(WebSocketChannel webSocket) async {
    await _peerConnection?.close();
    _peerConnection = await createPeerConnection({
      'iceServers': [],
      'sdpSemantics': 'unified-plan',
    });

    _localStream?.getTracks().forEach((track) {
      _peerConnection!.addTrack(track, _localStream!);
    });

    _peerConnection!.onIceCandidate = (RTCIceCandidate candidate) {
      if (candidate.candidate != null) {
        webSocket.sink.add(jsonEncode({
          'type': 'candidate',
          'candidate': candidate.toMap(),
        }));
      }
    };

    webSocket.stream.listen((message) async {
      final data = jsonDecode(message as String);
      if (data['type'] == 'ready') {
        final offer = await _peerConnection!.createOffer();
        await _peerConnection!.setLocalDescription(offer);
        webSocket.sink.add(jsonEncode({
          'type': 'offer',
          'sdp': offer.sdp,
        }));
      } else if (data['type'] == 'answer') {
        await _peerConnection!.setRemoteDescription(
          RTCSessionDescription(data['sdp'], 'answer'),
        );
      } else if (data['type'] == 'candidate') {
        final c = data['candidate'];
        await _peerConnection!.addCandidate(
          RTCIceCandidate(c['candidate'], c['sdpMid'], c['sdpMLineIndex']),
        );
      }
    });
  }

  Future<void> _stopBroadcast() async {
    await _peerConnection?.close();
    _peerConnection = null;
    _localStream?.getTracks().forEach((t) => t.stop());
    await _localStream?.dispose();
    _localStream = null;
    await _activeSocket?.sink.close();
    await _httpServer?.close(force: true);
    _httpServer = null;
    if (FlutterBackground.isBackgroundExecutionEnabled) {
      await FlutterBackground.disableBackgroundExecution();
    }

    setState(() {
      _isCasting = false;
      _serverUrl = 'Durduruldu';
    });
  }

  @override
  void dispose() {
    _stopBroadcast();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('TurboCast 60 FPS'),
        centerTitle: true,
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                _isCasting ? Icons.cast_connected : Icons.cast,
                size: 84,
                color: _isCasting ? Colors.greenAccent : const Color(0xFF38BDF8),
              ),
              const SizedBox(height: 24),
              Text(
                _isCasting ? 'Yayın Aktif!' : 'Ekran Yansıtmaya Hazır',
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SelectableText(
                  _serverUrl,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF38BDF8),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Bilgisayardaki Chrome tarayıcısına yukarıdaki adresi yazın.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70),
              ),
              const SizedBox(height: 36),
              SizedBox(
                width: double.infinity,
                height: 56,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _isCasting ? Colors.redAccent : const Color(0xFF38BDF8),
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  onPressed: _isCasting ? _stopBroadcast : _startBroadcast,
                  child: Text(
                    _isCasting ? 'YAYINI DURDUR' : 'BAŞLA',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const String _receiverHtml = '''
<!DOCTYPE html>
<html lang="tr">
<head>
  <meta charset="UTF-8">
  <title>TurboCast Alıcı</title>
  <style>
    body { margin: 0; background: #000; display: flex; justify-content: center; align-items: center; height: 100vh; overflow: hidden; font-family: sans-serif; color: #fff; }
    video { width: 100%; height: 100%; object-fit: contain; }
    #status { position: absolute; top: 16px; left: 16px; background: rgba(0,0,0,0.6); padding: 8px 14px; border-radius: 8px; font-size: 14px; }
  </style>
</head>
<body>
  <div id="status">Bağlanıyor...</div>
  <video id="remoteVideo" autoplay playsinline muted></video>
  <script>
    const statusEl = document.getElementById('status');
    const videoEl = document.getElementById('remoteVideo');
    const ws = new WebSocket('ws://' + location.host);
    const pc = new RTCPeerConnection({ iceServers: [] });

    pc.ontrack = (event) => {
      videoEl.srcObject = event.streams[0];
      statusEl.textContent = 'TurboCast Canlı (60 FPS)';
      setTimeout(() => { statusEl.style.display = 'none'; }, 3000);
    };

    pc.onicecandidate = (event) => {
      if (event.candidate) {
        ws.send(JSON.stringify({ type: 'candidate', candidate: event.candidate }));
      }
    };

    ws.onopen = () => {
      ws.send(JSON.stringify({ type: 'ready' }));
    };

    ws.onmessage = async (event) => {
      const data = JSON.parse(event.data);
      if (data.type === 'offer') {
        await pc.setRemoteDescription(new RTCSessionDescription({ type: 'offer', sdp: data.sdp }));
        const answer = await pc.createAnswer();
        await pc.setLocalDescription(answer);
        ws.send(JSON.stringify({ type: 'answer', sdp: answer.sdp }));
      } else if (data.type === 'candidate') {
        await pc.addCandidate(new RTCIceCandidate(data.candidate));
      }
    };
  </script>
</body>
</html>
''';
