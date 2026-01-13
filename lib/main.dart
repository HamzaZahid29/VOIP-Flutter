import 'package:flutter/material.dart';
import 'package:socket_io_client/socket_io_client.dart' as IO;
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'dart:convert';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'WebRTC VoIP Demo',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      home: const VoIPHomePage(),
    );
  }
}

class VoIPHomePage extends StatefulWidget {
  const VoIPHomePage({super.key});

  @override
  State<VoIPHomePage> createState() => _VoIPHomePageState();
}

class _VoIPHomePageState extends State<VoIPHomePage> {
  late IO.Socket socket;
  String? myUserId;
  String? targetUserId;
  RTCPeerConnection? peerConnection;
  MediaStream? localStream;

  bool isConnected = false;
  bool isInCall = false;
  bool isIncomingCall = false;
  String? incomingCallerId;

  final TextEditingController userIdController = TextEditingController();
  final TextEditingController targetUserIdController = TextEditingController();

  // STUN/TURN servers configuration
  final Map<String, dynamic> configuration = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
    ]
  };

  final Map<String, dynamic> offerSdpConstraints = {
    'mandatory': {
      'OfferToReceiveAudio': true,
      'OfferToReceiveVideo': false,
    },
    'optional': [],
  };

  @override
  void initState() {
    super.initState();
    initializeSocket();
  }

  void initializeSocket() {
    // Android Emulator: use 10.0.2.2
    // iOS Simulator: use localhost
    // Physical Device: use your computer's IP (e.g., 192.168.1.100)
    socket = IO.io('http://10.0.2.2:3000', <String, dynamic>{
      'transports': ['websocket'],
      'autoConnect': false,
    });

    // Add connection event listeners
    socket.onConnect((_) {
      print('Socket connected: ${socket.id}');
    });

    socket.onConnectError((data) {
      print('Connection Error: $data');
      _showSnackBar('Connection failed: $data');
    });

    socket.onDisconnect((_) {
      print('Socket disconnected');
      setState(() {
        isConnected = false;
      });
    });

    socket.onError((data) {
      print('Socket Error: $data');
    });

    socket.on('registered', (data) {
      print('Registered: $data');
      setState(() {
        isConnected = true;
        myUserId = data['userId'];
      });
      _showSnackBar('Connected as User $myUserId');
    });

    socket.on('incoming-call', (data) async {
      print('Incoming call from: ${data['callerId']}');
      setState(() {
        isIncomingCall = true;
        incomingCallerId = data['callerId'];
      });

      // Store the offer for when user accepts
      await _handleIncomingCall(data['offer']);
    });

    socket.on('call-answered', (data) async {
      print('Call answered');
      await peerConnection?.setRemoteDescription(
          RTCSessionDescription(data['answer']['sdp'], data['answer']['type'])
      );
    });

    socket.on('ice-candidate', (data) async {
      if (data['candidate'] != null) {
        await peerConnection?.addCandidate(
            RTCIceCandidate(
              data['candidate']['candidate'],
              data['candidate']['sdpMid'],
              data['candidate']['sdpMLineIndex'],
            )
        );
      }
    });

    socket.on('call-rejected', (data) {
      _showSnackBar('Call rejected by ${data['rejectedBy']}');
      _endCall();
    });

    socket.on('call-ended', (data) {
      _showSnackBar('Call ended by ${data['endedBy']}');
      _endCall();
    });

    socket.on('call-error', (data) {
      _showSnackBar('Error: ${data['message']}');
    });
  }

  Future<void> connectToServer() async {
    if (userIdController.text.isEmpty) {
      _showSnackBar('Please enter your user ID');
      return;
    }

    print('Attempting to connect to server...');
    _showSnackBar('Connecting to server...');

    socket.connect();

    // Wait a bit and then register
    await Future.delayed(const Duration(milliseconds: 500));
    print('Emitting register event with userId: ${userIdController.text}');
    socket.emit('register', userIdController.text);
  }

  Future<void> _initializePeerConnection() async {
    // Get audio stream
    localStream = await navigator.mediaDevices.getUserMedia({
      'audio': true,
      'video': false,
    });

    // Create peer connection
    peerConnection = await createPeerConnection(configuration);

    // Add local stream tracks
    localStream?.getTracks().forEach((track) {
      peerConnection?.addTrack(track, localStream!);
    });

    // Handle ICE candidates
    peerConnection?.onIceCandidate = (RTCIceCandidate candidate) {
      socket.emit('ice-candidate', {
        'targetUserId': targetUserId ?? incomingCallerId,
        'candidate': {
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        }
      });
    };

    // Handle remote stream
    peerConnection?.onTrack = (RTCTrackEvent event) {
      print('Remote track received');
      if (event.streams.isNotEmpty) {
        // Remote audio will play automatically
      }
    };

    peerConnection?.onConnectionState = (RTCPeerConnectionState state) {
      print('Connection state: $state');
    };
  }

  Future<void> makeCall() async {
    if (targetUserIdController.text.isEmpty) {
      _showSnackBar('Please enter target user ID');
      return;
    }

    setState(() {
      targetUserId = targetUserIdController.text;
      isInCall = true;
    });

    await _initializePeerConnection();

    // Create offer
    RTCSessionDescription offer = await peerConnection!.createOffer(offerSdpConstraints);
    await peerConnection!.setLocalDescription(offer);

    // Send offer to target user
    socket.emit('call-offer', {
      'targetUserId': targetUserId,
      'callerId': myUserId,
      'offer': {
        'sdp': offer.sdp,
        'type': offer.type,
      }
    });

    _showSnackBar('Calling User $targetUserId...');
  }

  Future<void> _handleIncomingCall(dynamic offer) async {
    await _initializePeerConnection();

    // Set remote description
    await peerConnection?.setRemoteDescription(
        RTCSessionDescription(offer['sdp'], offer['type'])
    );
  }

  Future<void> acceptCall() async {
    if (peerConnection == null) return;

    // Create answer
    RTCSessionDescription answer = await peerConnection!.createAnswer(offerSdpConstraints);
    await peerConnection!.setLocalDescription(answer);

    // Send answer
    socket.emit('call-answer', {
      'targetUserId': incomingCallerId,
      'answer': {
        'sdp': answer.sdp,
        'type': answer.type,
      }
    });

    setState(() {
      isIncomingCall = false;
      isInCall = true;
      targetUserId = incomingCallerId;
    });

    _showSnackBar('Call connected');
  }

  void rejectCall() {
    socket.emit('call-reject', {
      'targetUserId': incomingCallerId,
    });

    setState(() {
      isIncomingCall = false;
      incomingCallerId = null;
    });

    _endCall();
    _showSnackBar('Call rejected');
  }

  void endCall() {
    socket.emit('call-end', {
      'targetUserId': targetUserId ?? incomingCallerId,
    });

    _endCall();
    _showSnackBar('Call ended');
  }

  void _endCall() {
    peerConnection?.close();
    peerConnection = null;
    localStream?.dispose();
    localStream = null;

    setState(() {
      isInCall = false;
      isIncomingCall = false;
      targetUserId = null;
      incomingCallerId = null;
    });
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  @override
  void dispose() {
    socket.disconnect();
    socket.dispose();
    peerConnection?.close();
    localStream?.dispose();
    userIdController.dispose();
    targetUserIdController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        title: const Text('WebRTC VoIP Demo'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Connection Section
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  children: [
                    Text(
                      isConnected ? 'Connected as User $myUserId' : 'Not Connected',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: isConnected ? Colors.green : Colors.red,
                      ),
                    ),
                    if (!isConnected) ...[
                      const SizedBox(height: 16),
                      TextField(
                        controller: userIdController,
                        decoration: const InputDecoration(
                          labelText: 'Your User ID (1 or 2)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      ElevatedButton(
                        onPressed: connectToServer,
                        child: const Text('Connect to Server'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),

            // Incoming Call Section
            if (isIncomingCall)
              Card(
                color: Colors.green.shade50,
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    children: [
                      const Icon(Icons.phone_in_talk, size: 48, color: Colors.green),
                      const SizedBox(height: 8),
                      Text(
                        'Incoming call from User $incomingCallerId',
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          ElevatedButton.icon(
                            onPressed: acceptCall,
                            icon: const Icon(Icons.call),
                            label: const Text('Accept'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green,
                              foregroundColor: Colors.white,
                            ),
                          ),
                          ElevatedButton.icon(
                            onPressed: rejectCall,
                            icon: const Icon(Icons.call_end),
                            label: const Text('Reject'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.red,
                              foregroundColor: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

            // Active Call Section
            if (isInCall && !isIncomingCall)
              Card(
                color: Colors.blue.shade50,
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    children: [
                      const Icon(Icons.phone_in_talk, size: 48, color: Colors.blue),
                      const SizedBox(height: 8),
                      Text(
                        'In call with User $targetUserId',
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 16),
                      ElevatedButton.icon(
                        onPressed: endCall,
                        icon: const Icon(Icons.call_end),
                        label: const Text('End Call'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red,
                          foregroundColor: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // Make Call Section
            if (isConnected && !isInCall && !isIncomingCall) ...[
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    children: [
                      const Text(
                        'Make a Call',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: targetUserIdController,
                        decoration: const InputDecoration(
                          labelText: 'Target User ID',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      ElevatedButton.icon(
                        onPressed: makeCall,
                        icon: const Icon(Icons.call),
                        label: const Text('Call'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}