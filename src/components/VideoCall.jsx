import React, { useEffect, useRef, useState } from 'react';
import { Mic, MicOff, Video, VideoOff, PhoneOff } from 'lucide-react';
import './VideoCall.css';

const configuration = {
  iceServers: [
    { urls: 'stun:stun.l.google.com:19302' },
    { urls: 'stun:stun1.l.google.com:19302' }
  ]
};

export default function VideoCall({ channel, isInitiator, onEndCall, remoteUser, currentUser, registerSignalHandler }) {
  const localVideoRef = useRef(null);
  const remoteVideoRef = useRef(null);
  const peerConnectionRef = useRef(null);
  const localStreamRef = useRef(null);

  const [isMuted, setIsMuted] = useState(false);
  const [isVideoOff, setIsVideoOff] = useState(false);
  const [connectionState, setConnectionState] = useState('Connecting...');

  useEffect(() => {
    let isComponentMounted = true;
    let unregisterSignalHandler = null;

    const initCall = async () => {
      try {
        // 1. Get Local Media
        const stream = await navigator.mediaDevices.getUserMedia({ video: true, audio: true });
        if (!isComponentMounted) {
          // Unmounted (call ended or role switched) while waiting for media: release the camera/mic.
          stream.getTracks().forEach(track => track.stop());
          return;
        }
        
        localStreamRef.current = stream;
        if (localVideoRef.current) {
          localVideoRef.current.srcObject = stream;
        }

        // 2. Setup Peer Connection
        const pc = new RTCPeerConnection(configuration);
        peerConnectionRef.current = pc;

        // Add local tracks to PC
        stream.getTracks().forEach(track => {
          pc.addTrack(track, stream);
        });

        // Handle remote tracks
        pc.ontrack = (event) => {
          if (remoteVideoRef.current && remoteVideoRef.current.srcObject !== event.streams[0]) {
            remoteVideoRef.current.srcObject = event.streams[0];
            setConnectionState('Connected');
          }
        };

        // Handle ICE candidates
        pc.onicecandidate = (event) => {
          if (event.candidate && isComponentMounted) {
            channel.send({
              type: 'broadcast',
              event: 'webrtc_ice_candidate',
              payload: { candidate: event.candidate, userId: currentUser.id }
            });
          }
        };

        pc.onconnectionstatechange = () => {
          if (!isComponentMounted) return;
          if (pc.connectionState === 'disconnected' || pc.connectionState === 'failed' || pc.connectionState === 'closed') {
            handleEndCall();
          }
        };

        // One offer and one answer per call; role is fixed at mount (isInitiator may change later as a prop).
        let offerSent = false;
        let offerAnswered = false;
        let answerAccepted = false;
        const pendingCandidates = [];

        const flushCandidates = async () => {
          while (pendingCandidates.length > 0) {
            const candidate = pendingCandidates.shift();
            try {
              await pc.addIceCandidate(new RTCIceCandidate(candidate));
            } catch (e) { console.error("Error adding ice candidate", e); }
          }
        };

        const sendOffer = async () => {
          if (offerSent) return;
          offerSent = true;
          try {
            const offer = await pc.createOffer();
            await pc.setLocalDescription(offer);
            channel.send({
              type: 'broadcast',
              event: 'webrtc_offer',
              payload: { offer, userId: currentUser.id }
            });
          } catch (e) { console.error("Error creating offer", e); }
        };

        const sendReady = () => {
          channel.send({
            type: 'broadcast',
            event: 'webrtc_ready',
            payload: { userId: currentUser.id, role: isInitiator ? 'caller' : 'callee' }
          });
        };

        const onReady = (payload) => {
          const peerRole = payload.payload.role;
          if (isInitiator && peerRole === 'callee') {
            // The callee's listeners are attached, so the offer will not be lost.
            // A ready from a caller instance (e.g. the other side before it yielded in a glare) never triggers an offer.
            sendOffer();
          } else if (!isInitiator && peerRole === 'caller' && !offerAnswered) {
            // The caller came up after our first ready; tell it again.
            sendReady();
          }
        };

        const onOffer = async (payload) => {
          // Only the callee answers, and only the first offer of this call.
          if (isInitiator || offerAnswered) return;
          offerAnswered = true;
          try {
            await pc.setRemoteDescription(new RTCSessionDescription(payload.payload.offer));
            await flushCandidates();
            const answer = await pc.createAnswer();
            await pc.setLocalDescription(answer);
            channel.send({
              type: 'broadcast',
              event: 'webrtc_answer',
              payload: { answer, userId: currentUser.id }
            });
          } catch (e) { console.error("Error handling offer", e); }
        };

        const onAnswer = async (payload) => {
          // Only the caller takes an answer, only after its own offer, and only once.
          if (!isInitiator || !offerSent || answerAccepted) return;
          answerAccepted = true;
          try {
            await pc.setRemoteDescription(new RTCSessionDescription(payload.payload.answer));
            await flushCandidates();
          } catch (e) { console.error("Error handling answer", e); }
        };

        const onIceCandidate = async (payload) => {
          // Candidates that arrive before the remote description are queued.
          if (!pc.remoteDescription) {
            pendingCandidates.push(payload.payload.candidate);
            return;
          }
          try {
            await pc.addIceCandidate(new RTCIceCandidate(payload.payload.candidate));
          } catch (e) { console.error("Error adding ice candidate", e); }
        };

        // 3. Signaling: Chats.jsx subscribes to the webrtc_* events a single time per chat and
        // forwards them to the handler registered here. call_ended is handled in Chats.jsx
        // (it unmounts this component).
        const handleSignal = (event, payload) => {
          if (!isComponentMounted || !payload?.payload || payload.payload.userId === currentUser.id) return;
          if (event === 'webrtc_ready') onReady(payload);
          else if (event === 'webrtc_offer') onOffer(payload);
          else if (event === 'webrtc_answer') onAnswer(payload);
          else if (event === 'webrtc_ice_candidate') onIceCandidate(payload);
        };
        unregisterSignalHandler = registerSignalHandler(handleSignal);

        // 4. Announce that our listeners are attached; the caller sends its offer once the callee is ready.
        sendReady();
      } catch (err) {
        console.error("Media error:", err);
        // An instance that was already unmounted must not end the call that replaced it.
        if (!isComponentMounted) return;
        setConnectionState('Camera/Mic permission denied.');
        setTimeout(() => {
          if (isComponentMounted) handleEndCall();
        }, 3000);
      }
    };

    initCall();

    return () => {
      isComponentMounted = false;
      // Clears the forwarded handler only if it is still ours (a remount may already have replaced it).
      if (unregisterSignalHandler) unregisterSignalHandler();
      // Stops tracks and closes the connection; no broadcast here.
      cleanup();
    };
  }, []); // Run once on mount

  const cleanup = () => {
    if (localStreamRef.current) {
      localStreamRef.current.getTracks().forEach(track => track.stop());
    }
    if (peerConnectionRef.current) {
      peerConnectionRef.current.close();
    }
  };

  const handleEndCall = (broadcast = true) => {
    cleanup();
    if (broadcast) {
      channel.send({
        type: 'broadcast',
        event: 'call_ended',
        payload: { userId: currentUser.id }
      });
    }
    onEndCall();
  };

  const toggleMute = () => {
    if (localStreamRef.current) {
      const audioTrack = localStreamRef.current.getAudioTracks()[0];
      if (audioTrack) {
        audioTrack.enabled = !audioTrack.enabled;
        setIsMuted(!audioTrack.enabled);
      }
    }
  };

  const toggleVideo = () => {
    if (localStreamRef.current) {
      const videoTrack = localStreamRef.current.getVideoTracks()[0];
      if (videoTrack) {
        videoTrack.enabled = !videoTrack.enabled;
        setIsVideoOff(!videoTrack.enabled);
      }
    }
  };

  return (
    <div className="video-call-overlay">
      <div className="video-container">
        <video 
          ref={remoteVideoRef} 
          autoPlay 
          playsInline 
          className="remote-video"
        />
        <video 
          ref={localVideoRef} 
          autoPlay 
          playsInline 
          muted 
          className={`local-video ${isVideoOff ? 'hidden' : ''}`}
        />
        
        {connectionState !== 'Connected' && (
          <div className="connection-status">
            {remoteUser?.avatar_url ? (
              <img src={remoteUser.avatar_url} alt="avatar" className="pulsing-avatar" />
            ) : (
              <div className="pulsing-avatar placeholder"></div>
            )}
            <h3>{connectionState}</h3>
            <p>with {remoteUser?.first_name}</p>
          </div>
        )}

        <div className="video-controls">
          <button className={`control-btn ${isMuted ? 'danger' : ''}`} onClick={toggleMute}>
            {isMuted ? <MicOff size={24} /> : <Mic size={24} />}
          </button>
          <button className={`control-btn ${isVideoOff ? 'danger' : ''}`} onClick={toggleVideo}>
            {isVideoOff ? <VideoOff size={24} /> : <Video size={24} />}
          </button>
          <button className="control-btn end-call" onClick={() => handleEndCall(true)}>
            <PhoneOff size={24} />
          </button>
        </div>
      </div>
    </div>
  );
}
