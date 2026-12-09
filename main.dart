import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_web_socket/shelf_web_socket.dart';

void main() => runApp(const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: TurboCastHome(),
    ));

class TurboCastHome extends StatefulWidget {
  const TurboCastHome({super.key});
  @override
  State<TurboCastHome> createState() => _TurboCastHomeState();
}

class _TurboCastHomeState extends State<TurboCastHome> {
  bool isLive = false;
  String serverUrl = '';
  HttpServer? _server;
  MediaStream? _localStream;
  RTCPeerConnection? _pc;

  final String _viewerHtml = '''
<!DOCTYPE html>
<html>
<head>
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>TurboCast Live</title>
  <style>
    body { margin: 0; background: #000; display: flex; justify-content: center; align-items: center; height: 100vh; overflow: hidden; }
    video { width: 100vw; height: 100vh; object-fit: contain; }
  </style>
</head>
<body>
  <video id="v" autoplay playsinline muted></video>
  <script>
    const ws = new WebSocket('ws://' + location.host + '/ws');
    const pc = new RTCPeerConnection({ iceServers: [] });
    pc.ontrack = e => { document.getElementById('v').srcObject = e.streams[0]; };
    pc.onicecandidate = e => { if (e.candidate) ws.send(JSON.stringify({ type: 'ice', candidate: e.candidate })); };
    ws.onopen = async () => {
      pc.addTransceiver('video', { direction: 'recvonly' });
      const offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      ws.send(JSON.stringify({ type: 'offer', sdp: offer.sdp }));
    };
    ws.onmessage = async e => {
      const data = JSON.parse(e.data);
      if (data.type === 'answer') await pc.setRemoteDescription({ type: 'answer', sdp: data.sdp });
      if (data.type === 'ice') await pc.addIceCandidate(data.candidate);
    };
  </script>
</body>
</html>
''';

  Future<void> toggleBroadcast() async {
    if (isLive) {
      await _stopBroadcast();
      return;
    }

    try {
      final ip = await NetworkInfo().getWifiIP() ?? '192.168.1.X';
      _localStream = await navigator.mediaDevices.getDisplayMedia({
        'video': {'frameRate': 60, 'width': 1920, 'height': 1080},
        'audio': false,
      });

      final wsHandler = webSocketHandler((webSocket) async {
        _pc = await createPeerConnection({'iceServers': []});
        _localStream!.getTracks().forEach((t) => _pc!.addTrack(t, _localStream!));

        _pc!.onIceCandidate = (c) {
          webSocket.sink.add(jsonEncode({
            'type': 'ice',
            'candidate': {'candidate': c.candidate, 'sdpMid': c.sdpMid, 'sdpMLineIndex': c.sdpMLineIndex}
          }));
        };

        webSocket.stream.listen((msg) async {
          final data = jsonDecode(msg);
          if (data['type'] == 'offer') {
            await _pc!.setRemoteDescription(RTCSessionDescription(data['sdp'], 'offer'));
            final answer = await _pc!.createAnswer();
            await _pc!.setLocalDescription(answer);
            webSocket.sink.add(jsonEncode({'type': 'answer', 'sdp': answer.sdp}));
          } else if (data['type'] == 'ice') {
            final c = data['candidate'];
            await _pc!.addIceCandidate(RTCIceCandidate(c['candidate'], c['sdpMid'], c['sdpMLineIndex']));
          }
        });
      });

      final handler = Cascade().add((Request req) {
        if (req.url.path == 'ws') return wsHandler(req);
        return Response.ok(_viewerHtml, headers: {'content-type': 'text/html'});
      }).handler;

      _server = await shelf_io.serve(handler, InternetAddress.anyIPv4, 8080);
      setState(() {
        isLive = true;
        serverUrl = 'http://$ip:8080';
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Hata: $e')));
      }
    }
  }

  Future<void> _stopBroadcast() async {
    _localStream?.getTracks().forEach((t) => t.stop());
    await _pc?.close();
    await _server?.close(force: true);
    setState(() {
      
