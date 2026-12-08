import React, { useEffect, useState, useRef } from 'react';
import { createPortal } from 'react-dom';
import { motion, AnimatePresence } from 'framer-motion';
import { Send, ArrowLeft, Video, Check, X, ShieldAlert, User, MoreVertical, Ban, RefreshCw, HandHeart, BellOff, BellRing, UserMinus } from 'lucide-react';
import { supabase } from '../lib/supabase';
import { useAuth } from '../contexts/AuthContext';
import ThreadIcon from '../components/ThreadIcon';
import VideoCall from '../components/VideoCall';
import { Capacitor } from '@capacitor/core';
import { useBackButton } from '../hooks/useBackButton';
import { useRingtone } from '../hooks/useRingtone';
import { Haptics, ImpactStyle } from '@capacitor/haptics';
import MascotImg from '../assets/mascot.png';
import MascotHugImg from '../assets/mascot_hug.jpg';
import './Chats.css';

const Chats = () => {
  const { user } = useAuth();
  const [matches, setMatches] = useState([]);
  const [pendingRequests, setPendingRequests] = useState([]);
  const [sentRequests, setSentRequests] = useState([]);
  const [activeChat, setActiveChat] = useState(null);
  const [messages, setMessages] = useState([]);
  const [inputText, setInputText] = useState('');
  const [safetyWarning, setSafetyWarning] = useState(false);
  const [showBlockMenu, setShowBlockMenu] = useState(false);
  const [isTyping, setIsTyping] = useState(false);
  const typingTimeoutRef = useRef(null);
  const chatChannelRef = useRef(null);
  const messagesEndRef = useRef(null);
  const textareaRef = useRef(null);

  useEffect(() => {
    fetchMatches();
  }, []);

  const [videoCallState, setVideoCallState] = useState(null); // 'calling', 'receiving', 'connected'
  // 'caller' or 'callee' for the current call; a role change remounts <VideoCall>.
  const [callRole, setCallRole] = useState(null);
  // Broadcast handlers are registered once per chat, so they read call state through a ref.
  const videoCallStateRef = useRef(null);
  const setCallState = (next, role) => {
    videoCallStateRef.current = next;
    setVideoCallState(next);
    if (next === null) setCallRole(null);
    else if (role !== undefined) setCallRole(role);
  };
  useEffect(() => {
    videoCallStateRef.current = videoCallState;
  }, [videoCallState]);

  // The current <VideoCall>'s signalling handler; the channel's webrtc_* listeners forward to it.
  const signalHandlerRef = useRef(null);
  const registerSignalHandler = (fn) => {
    signalHandlerRef.current = fn;
    return () => {
      // Only clear our own registration: a remounted instance may have replaced it already.
      if (signalHandlerRef.current === fn) signalHandlerRef.current = null;
    };
  };

  // An unanswered outgoing call stops ringing after 45 seconds.
  useEffect(() => {
    if (videoCallState !== 'calling') return;
    const timer = setTimeout(() => {
      if (videoCallStateRef.current !== 'calling') return;
      setCallState(null);
      chatChannelRef.current?.send({
        type: 'broadcast',
        event: 'call_ended',
        payload: { userId: user.id }
      });
    }, 45000);
    return () => clearTimeout(timer);
  }, [videoCallState, user.id]);
  const [isMuted, setIsMuted] = useState(false);
  const [showHug, setShowHug] = useState(false);
  const [showAcceptMascot, setShowAcceptMascot] = useState(false);
  const [acceptedMatchId, setAcceptedMatchId] = useState(null);

  useEffect(() => {
    if (acceptedMatchId) {
      setShowAcceptMascot(true);
      const timer = setTimeout(async () => {
        setShowAcceptMascot(false);
        await supabase.from('matches').update({ status: 'accepted' }).eq('id', acceptedMatchId);
        fetchMatches();
        setAcceptedMatchId(null);
      }, 2500);
      return () => clearTimeout(timer);
    }
  }, [acceptedMatchId]);

  useRingtone(videoCallState === 'receiving' || videoCallState === 'calling');

  useBackButton(() => {
    if (videoCallState) {
      // First back button press ends the video call if active
      setCallState(null);
      chatChannelRef.current?.send({
        type: 'broadcast',
        event: 'call_ended',
        payload: { userId: user.id }
      });
      return true; // Handled
    }
    if (activeChat) {
      // Second back button press goes back to the list
      setActiveChat(null);
      return true; // Handled
    }
    return false; // Let default router handle it
  });

  useEffect(() => {
    if (activeChat) {
      fetchMessages(activeChat.match_id);

      // Opt-in private channel: needs authorization policies on realtime.messages, so it stays off by default.
      const usePrivateChannel = import.meta.env.VITE_REALTIME_PRIVATE === 'true';
      let cancelled = false;

      const channel = supabase
        .channel(`chat_${activeChat.match_id}`, usePrivateChannel ? { config: { private: true } } : undefined)
        .on('postgres_changes', {
          event: 'INSERT', 
          schema: 'public', 
          table: 'messages',
          filter: `match_id=eq.${activeChat.match_id}`
        }, (payload) => {
          setMessages(prev => {
            const exists = prev?.find(m => m.id === payload.new.id);
            if (exists) return prev;
            return [...(prev || []), payload.new];
          });
          scrollToBottom();
        })
        .on('broadcast', { event: 'typing' }, (payload) => {
          if (payload?.payload?.userId !== user?.id) {
            setIsTyping(payload?.payload?.typing || false);
          }
        })
        .on('broadcast', { event: 'call_invite' }, (payload) => {
          if (payload?.payload?.userId === user?.id) return;
          if (videoCallStateRef.current === null) {
            // Ring only when idle.
            setCallState('receiving');
          } else if (videoCallStateRef.current === 'calling') {
            if (String(user.id) > String(activeChat.id)) {
              // Both pressed call: the higher user id yields and becomes the callee (it already chose to call).
              setCallState('connected', 'callee');
              channel.send({
                type: 'broadcast',
                event: 'call_accepted',
                payload: { userId: user.id }
              });
            } else {
              // The lower user id stays caller; re-send our invite in case the first one was missed, so the other side yields.
              channel.send({
                type: 'broadcast',
                event: 'call_invite',
                payload: { userId: user.id }
              });
            }
          }
        })
        .on('broadcast', { event: 'call_accepted' }, (payload) => {
          // Only the side that placed the call may move to 'connected' on a remote accept.
          if (payload?.payload?.userId !== user?.id && videoCallStateRef.current === 'calling') {
            setCallState('connected');
          }
        })
        .on('broadcast', { event: 'call_declined' }, (payload) => {
          if (payload?.payload?.userId !== user?.id && videoCallStateRef.current === 'calling') {
            setCallState(null);
            alert(`${activeChat.first_name} declined the call.`);
          }
        })
        .on('broadcast', { event: 'call_ended' }, (payload) => {
          if (payload?.payload?.userId !== user?.id && videoCallStateRef.current !== null) {
            setCallState(null);
          }
        })
        .on('broadcast', { event: 'mascot_hug' }, async (payload) => {
          if (payload?.payload?.userId !== user?.id) {
            if (Capacitor.isNativePlatform()) {
              await Haptics.impact({ style: ImpactStyle.Heavy });
              setTimeout(() => Haptics.impact({ style: ImpactStyle.Heavy }), 400);
            }
            setShowHug(true);
            setTimeout(() => setShowHug(false), 4000);
          }
        });

      // WebRTC signalling: registered once per channel and forwarded to the mounted <VideoCall>, if any.
      ['webrtc_ready', 'webrtc_offer', 'webrtc_answer', 'webrtc_ice_candidate'].forEach((eventName) => {
        channel.on('broadcast', { event: eventName }, (payload) => {
          signalHandlerRef.current?.(eventName, payload);
        });
      });

      if (usePrivateChannel) {
        // Private channels need the user's JWT on the socket before joining.
        supabase.realtime.setAuth()
          .catch((err) => console.error('Realtime setAuth error:', err))
          .finally(() => {
            if (!cancelled) channel.subscribe();
          });
      } else {
        channel.subscribe();
      }

      // Initialize mute state for this chat
      setIsMuted(localStorage.getItem(`muted_${activeChat.match_id}`) === 'true');

      chatChannelRef.current = channel;

      return () => {
        cancelled = true;
        // A call never carries over to another chat.
        if (videoCallStateRef.current !== null) {
          channel.send({
            type: 'broadcast',
            event: 'call_ended',
            payload: { userId: user.id }
          });
          setCallState(null);
        }
        supabase.removeChannel(channel);
        chatChannelRef.current = null;
      };
    }
  }, [activeChat]);

  const handleTyping = (e) => {
    setInputText(e.target.value);
    
    // Auto-resize logic for textarea
    if (e.target.tagName.toLowerCase() === 'textarea') {
      e.target.style.height = 'auto';
      e.target.style.height = Math.min(e.target.scrollHeight, 120) + 'px';
    }

    if (chatChannelRef.current) {
      chatChannelRef.current.send({
        type: 'broadcast',
        event: 'typing',
        payload: { typing: true, userId: user.id }
      });

      if (typingTimeoutRef.current) clearTimeout(typingTimeoutRef.current);
      
      typingTimeoutRef.current = setTimeout(() => {
        chatChannelRef.current?.send({
          type: 'broadcast',
          event: 'typing',
          payload: { typing: false, userId: user.id }
        });
      }, 2000);
    }
  };

  function scrollToBottom() {
    messagesEndRef.current?.scrollIntoView({ behavior: "smooth" });
  }

  async function fetchMatches() {
    try {
      const { data, error } = await supabase
        .from('matches')
        .select(`
          id, status, requester_id, receiver_id,
          requester:requester_id (id, first_name, avatar_url, current_mood),
          receiver:receiver_id (id, first_name, avatar_url, current_mood)
        `)
        .or(`requester_id.eq.${user.id},receiver_id.eq.${user.id}`);

      if (error) throw error;

      const pending = data.filter(m => m.status === 'pending' && m.receiver_id === user.id);
      const sent = data.filter(m => m.status === 'pending' && m.requester_id === user.id);
      const accepted = data.filter(m => m.status === 'accepted').map(m => {
        const otherUser = m.requester_id === user.id ? m.receiver : m.requester;
        return { match_id: m.id, ...otherUser };
      });

      setPendingRequests(pending);
      setSentRequests(sent);
      setMatches(accepted);
    } catch (err) {
      console.error(err);
    }
  };

  const handleAccept = async (matchId) => {
    if (Capacitor.isNativePlatform()) {
      await Haptics.impact({ style: ImpactStyle.Medium });
    }
    
    const overlay = document.createElement('div');
    overlay.style.cssText = "position: fixed; top: 0; left: 0; width: 100vw; height: 100vh; background: rgba(248, 244, 237, 0.95); z-index: 2147483647; display: flex; flex-direction: column; align-items: center; justify-content: center; animation: fade-in-scale 2.5s ease-out forwards; backdrop-filter: blur(10px); pointer-events: none;";
    overlay.innerHTML = `
      <img src="${MascotImg}" style="width: 180px; filter: drop-shadow(0px 10px 20px rgba(0,0,0,0.1));" />
      <h2 style="font-family: var(--font-serif); color: var(--primary-teal); margin-top: 24px; font-weight: normal;">Thread Connected.</h2>
    `;
    document.body.appendChild(overlay);

    setTimeout(async () => {
      if (document.body.contains(overlay)) {
        document.body.removeChild(overlay);
      }
      await supabase.from('matches').update({ status: 'accepted' }).eq('id', matchId);
      fetchMatches();
    }, 2500);
  };

  const handleDecline = async (matchId) => {
    await supabase.from('matches').update({ status: 'declined' }).eq('id', matchId);
    fetchMatches();
  };

  const handleWithdraw = async (matchId) => {
    if (window.confirm("Are you sure you want to withdraw this request?")) {
      const { error } = await supabase.from('matches').update({ status: 'declined' }).eq('id', matchId);
      if (error) {
        console.error("Error withdrawing request:", error);
        alert("Error withdrawing: " + error.message);
      }
      fetchMatches();
    }
  };

  async function fetchMessages(matchId) {
    const { data, error } = await supabase
      .from('messages')
      .select('*')
      .eq('match_id', matchId)
      .order('created_at', { ascending: true });
    
    if (!error) {
      setMessages(data || []);
      scrollToBottom();
    }
  };

  const handleUnmatch = async () => {
    if (window.confirm("Are you sure you want to unmatch? You won't be able to chat unless you connect again.")) {
      await supabase.from('matches').update({ status: 'declined' }).eq('id', activeChat.match_id);
      setActiveChat(null);
      setShowBlockMenu(false);
      fetchMatches();
    }
  };

  const handleMuteToggle = () => {
    const newState = !isMuted;
    setIsMuted(newState);
    if (newState) {
      localStorage.setItem(`muted_${activeChat.match_id}`, 'true');
    } else {
      localStorage.removeItem(`muted_${activeChat.match_id}`);
    }
    setShowBlockMenu(false);
  };

  const handleBlock = async () => {
    const blockedUserId = activeChat.id;
    if (window.confirm("Are you sure you want to block this user? You will not see their messages or profile anymore.")) {
      try {
        const { data: profileData } = await supabase
          .from('profiles_private')
          .select('blocked_users')
          .eq('id', user.id)
          .maybeSingle();
        const currentBlocks = Array.isArray(profileData?.blocked_users) ? profileData.blocked_users : [];
        
        if (!currentBlocks.includes(blockedUserId)) {
          const newBlocks = [...currentBlocks, blockedUserId];
          await supabase
            .from('profiles_private')
            .upsert({ id: user.id, blocked_users: newBlocks }, { onConflict: 'id' });
        }
        
        // Unmatch them to remove from chat list
        await supabase.from('matches').update({ status: 'declined' }).eq('id', activeChat.match_id);

        // Add to reports table for admin moderation
        await supabase.from('reports').insert([{
          reporter_id: user.id,
          reported_id: blockedUserId,
          reason: "User blocked and reported"
        }]);
        
        setActiveChat(null);
        setShowBlockMenu(false);
        fetchMatches();
      } catch (err) {
        console.error("Error blocking user", err);
      }
    }
  };

  const handleSend = async () => {
    if (!inputText.trim()) return;
    
    if (Capacitor.isNativePlatform()) {
      await Haptics.impact({ style: ImpactStyle.Light });
    }
    
    const messageText = inputText;
    const newMsg = {
      match_id: activeChat.match_id,
      sender_id: user.id,
      text: messageText
    };

    setInputText('');
    
    // Reset textarea height robustly after React state updates
    setTimeout(() => {
      if (textareaRef.current) {
        textareaRef.current.style.height = 'auto';
      }
    }, 10);
    
    const { data, error } = await supabase.from('messages').insert([newMsg]).select();
    
    if (error) {
      console.error("Error sending message:", error);
      return;
    }

    const inserted = data && data[0];
    if (inserted) {
      setMessages(prev => {
        // Prevent duplicate if Realtime event already added it
        if (prev.find(m => m.id === inserted.id)) return prev;
        return [...prev, inserted];
      });
    }

    // Small delay to ensure DOM is updated before scrolling
    setTimeout(scrollToBottom, 100);

    // The server only pushes for a fresh message we wrote, so it needs the stored row's id.
    const messageId = inserted?.id;
    if (messageId === undefined || messageId === null) return;

    // TRIGGER PUSH NOTIFICATION VIA LOCAL SERVER
    try {
      // The server resolves the receiver, their device token and the text from the stored message; it needs our access token.
      const { data: { session } } = await supabase.auth.getSession();
      const accessToken = session?.access_token;

      if (accessToken) {
        // Production web uses relative /api/notify; native Capacitor builds use VITE_API_BASE_URL.
        const apiBase = Capacitor.isNativePlatform()
          ? (import.meta.env.VITE_API_BASE_URL || '').replace(/\/$/, '')
          : '';
        if (import.meta.env.PROD && !apiBase && Capacitor.isNativePlatform()) {
          console.warn('VITE_API_BASE_URL is not set: push notifications cannot reach the server from a native build.');
        }
        const apiUrl = import.meta.env.PROD
          ? `${apiBase}/api/notify`
          : (Capacitor.isNativePlatform() ? 'http://10.0.2.2:3001/notify' : 'http://localhost:3001/notify');

        await fetch(apiUrl, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'Authorization': `Bearer ${accessToken}`
          },
          body: JSON.stringify({
            match_id: newMsg.match_id,
            message_id: messageId
          })
        });
      }
    } catch (err) {
      console.error("Push notification error:", err);
    }
  };

  if (!activeChat) {
    return (
      <div className="screen-container match-list-screen">
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
          <h2 className="screen-title">Connections</h2>
          <button 
            onClick={async () => {
              const btn = document.getElementById('chat-refresh-btn');
              if (btn) btn.style.transform = 'rotate(180deg)';
              await fetchMatches();
              if (btn) btn.style.transform = 'rotate(0deg)';
            }} 
            style={{ background: 'transparent', border: 'none', cursor: 'pointer', color: 'var(--primary-teal)' }}
          >
            <RefreshCw id="chat-refresh-btn" size={20} style={{ transition: 'transform 0.3s ease' }} />
          </button>
        </div>
        
        {pendingRequests.length > 0 && (
          <div className="pending-section">
            <h3>Pending Connections</h3>
            {pendingRequests.map(req => (
              <div key={req.id} className="match-item pending">
                <img src={req.requester.avatar_url} alt="avatar" />
                <div className="match-info">
                  <h4>{req.requester.first_name}</h4>
                  <span>wants to connect</span>
                </div>
                <div className="action-btns">
                  <button onClick={() => handleAccept(req.id)} className="accept-btn"><Check size={16}/></button>
                  <button onClick={() => handleDecline(req.id)} className="decline-btn"><X size={16}/></button>
                </div>
              </div>
            ))}
          </div>
        )}

        {sentRequests.length > 0 && (
          <div className="pending-section" style={{ marginTop: '20px' }}>
            <h3 style={{ color: 'var(--text-muted)' }}>Sent Requests</h3>
            {sentRequests.map(req => (
              <div key={req.id} className="match-item pending" style={{ opacity: 0.8 }}>
                <img src={req.receiver.avatar_url} alt="avatar" />
                <div className="match-info">
                  <h4>{req.receiver.first_name}</h4>
                  <span>Request pending...</span>
                </div>
                <div className="action-btns">
                  <button onClick={() => handleWithdraw(req.id)} className="decline-btn" style={{ width: 'auto', padding: '0 12px', fontSize: '0.8rem', gap: '4px' }}>
                    <X size={14}/> Withdraw
                  </button>
                </div>
              </div>
            ))}
          </div>
        )}

        {matches.length === 0 && pendingRequests.length === 0 && sentRequests.length === 0 && (
          <div className="empty-state">
            <ThreadIcon size={48} color="var(--accent-terracotta)" />
            <p>No threads yet. Head to Discover to meet someone new.</p>
          </div>
        )}

        {matches.length > 0 && (
          <div className="matches-list">
            <h3>Your Threads</h3>
            {matches.map(match => (
              <div key={match.match_id} className="match-item" onClick={() => setActiveChat(match)}>
                {match.avatar_url ? (
                  <img src={match.avatar_url} alt="avatar" />
                ) : (
                  <div className="avatar-placeholder"><User size={24} color="#FFF" /></div>
                )}
                <div className="match-info">
                  <h4>{match.first_name}</h4>
                  <span>{match.current_mood || 'Connected'}</span>
                </div>
              </div>
            ))}
          </div>
        )}
      </div>
    );
  }

  const canVideoCall = (messages || []).length >= 5;

  return (
    <div className="chat-container">
      <style>{`.bottom-nav { display: none !important; }`}</style>
      {/* Header */}
      <div className="chat-header">
        <button className="back-btn" onClick={() => setActiveChat(null)}><ArrowLeft size={20} /></button>
        <div className="chat-user-info">
          {activeChat.avatar_url ? (
            <img src={activeChat.avatar_url} alt={activeChat.first_name} className="chat-avatar" />
          ) : (
            <div className="avatar-placeholder" style={{ width: 40, height: 40, borderRadius: '50%', background: '#ccc', display: 'flex', alignItems: 'center', justifyContent: 'center' }}>
              <User size={20} color="#FFF" />
            </div>
          )}
          <div>
            <h3>{activeChat.first_name}</h3>
            <span className="status">{activeChat.current_mood}</span>
          </div>
        </div>
        <div className="chat-actions" style={{ position: 'relative', display: 'flex', gap: '10px' }}>
          {canVideoCall && (
            <button 
              className="video-btn" 
              onClick={() => {
                if (videoCallStateRef.current !== null) return;
                setCallState('calling', 'caller');
                chatChannelRef.current?.send({
                  type: 'broadcast',
                  event: 'call_invite',
                  payload: { userId: user.id }
                });
              }}
            >
              <Video size={20} />
            </button>
          )}
          <button 
            className="video-btn" 
            onClick={() => {
              chatChannelRef.current?.send({
                type: 'broadcast',
                event: 'mascot_hug',
                payload: { userId: user.id }
              });
              // Show it locally too
              setShowHug(true);
              setTimeout(() => setShowHug(false), 4000);
            }}
          >
            <HandHeart size={20} />
          </button>
          <button className="video-btn" onClick={() => setShowBlockMenu(!showBlockMenu)}>
            <MoreVertical size={20} />
          </button>
          {showBlockMenu && (
            <div className="block-menu">
              <button onClick={handleUnmatch} className="block-btn">
                <UserMinus size={16} /> Unmatch
              </button>
              <button onClick={handleMuteToggle} className="block-btn">
                {isMuted ? <><BellRing size={16} /> Unmute</> : <><BellOff size={16} /> Mute Notifications</>}
              </button>
              <button onClick={handleBlock} className="block-btn danger">
                <Ban size={16} /> Block & Report
              </button>
            </div>
          )}
        </div>
      </div>

      {/* Messages */}
      <div className="messages-area">
        <div className="static-safety-warning">
          <ShieldAlert size={14} />
          <span>For your safety, we recommend keeping conversations inside Dori 🌿</span>
        </div>
        
        <div className="chat-thread-line"></div>
        {(messages || []).map((msg) => {
          const isMe = msg.sender_id === user.id;
          const time = new Date(msg.created_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
          return (
            <motion.div 
              key={msg.id}
              className={`message-bubble ${isMe ? 'me' : 'them'}`}
              initial={{ opacity: 0, y: 10 }}
              animate={{ opacity: 1, y: 0 }}
            >
              <p>{msg.text}</p>
              <span className="msg-time">{time}</span>
            </motion.div>
          );
        })}
        {isTyping && (
          <motion.div 
            className="message-bubble them typing-indicator"
            initial={{ opacity: 0, y: 10 }}
            animate={{ opacity: 1, y: 0 }}
          >
            <div className="dot"></div>
            <div className="dot"></div>
            <div className="dot"></div>
          </motion.div>
        )}
        <div ref={messagesEndRef} />
      </div>

      {/* Input */}
      <div className="chat-input-area">
        <div className="input-wrapper">
          <textarea 
            ref={textareaRef}
            rows="1"
            placeholder="Type gently..." 
            value={inputText}
            onChange={handleTyping}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && !e.shiftKey) {
                e.preventDefault();
                if (inputText.trim()) handleSend();
              }
            }}
          />
          <button className="send-btn" onClick={handleSend} disabled={!inputText.trim()}>
            <Send size={18} />
          </button>
        </div>
      </div>

      {videoCallState === 'receiving' && (
        <div className="incoming-call-modal">
          <div className="incoming-call-content">
            <div className="pulsing-avatar" style={{ backgroundImage: `url(${activeChat.avatar_url})`, backgroundSize: 'cover' }}>
              {!activeChat.avatar_url && <User size={40} color="#FFF" style={{margin: 20}}/>}
            </div>
            <h3>{activeChat.first_name} is calling...</h3>
            <div className="call-actions">
              <button 
                className="control-btn end-call" 
                onClick={() => {
                  if (videoCallStateRef.current !== 'receiving') return;
                  setCallState(null);
                  chatChannelRef.current?.send({
                    type: 'broadcast',
                    event: 'call_declined',
                    payload: { userId: user.id }
                  });
                }}
              >
                <X size={24} />
              </button>
              <button 
                className="control-btn" 
                style={{ backgroundColor: 'var(--primary-teal)' }}
                onClick={() => {
                  // Local consent: only a ringing call can be accepted.
                  if (videoCallStateRef.current !== 'receiving') return;
                  setCallState('connected', 'callee'); // we are not initiator, we wait for offer
                  chatChannelRef.current?.send({
                    type: 'broadcast',
                    event: 'call_accepted',
                    payload: { userId: user.id }
                  });
                }}
              >
                <Video size={24} />
              </button>
            </div>
          </div>
        </div>
      )}

      
      {(videoCallState === 'calling' || videoCallState === 'connected') && callRole && (
        <VideoCall
          key={callRole}
          channel={chatChannelRef.current}
          isInitiator={callRole === 'caller'}
          onEndCall={() => setCallState(null)}
          registerSignalHandler={registerSignalHandler}
          remoteUser={activeChat}
          currentUser={user}
        />
      )}

    
<AnimatePresence>
        {showHug && (
          <motion.div 
            key="hug-mascot-overlay"
            className="mascot-hug-overlay"
            initial={{ opacity: 0, scale: 0.95 }}
            animate={{ opacity: 1, scale: 1 }}
            exit={{ opacity: 0, scale: 1.05 }}
            transition={{ duration: 0.6, ease: "easeOut" }}
            style={{
              position: 'fixed',
              top: 0, left: 0, right: 0, bottom: 0,
              display: 'flex',
              flexDirection: 'column',
              alignItems: 'center',
              justifyContent: 'center',
              backgroundColor: 'rgba(248, 244, 237, 0.93)',
              backdropFilter: 'blur(12px)',
              zIndex: 9999999,
              pointerEvents: 'none'
            }}
          >
            <div style={{ position: 'relative', width: '240px', height: '240px', display: 'flex', alignItems: 'center', justifyContent: 'center' }}>
              {/* Terracotta Inner Warm Glow */}
              <motion.div
                animate={{ scale: [1, 1.15, 1], opacity: [0.3, 0.7, 0.3] }}
                transition={{ repeat: Infinity, duration: 3, ease: "easeInOut" }}
                style={{
                  position: 'absolute',
                  width: '100%',
                  height: '100%',
                  borderRadius: '50%',
                  background: 'radial-gradient(circle, var(--accent-terracotta) 0%, rgba(217, 119, 106, 0) 70%)',
                  filter: 'blur(30px)',
                  zIndex: 1
                }}
              />
              {/* Gold Outer Radiant Glow */}
              <motion.div
                animate={{ scale: [1.1, 0.95, 1.1], opacity: [0.15, 0.4, 0.15], rotate: [0, 15, 0] }}
                transition={{ repeat: Infinity, duration: 4, ease: "easeInOut" }}
                style={{
                  position: 'absolute',
                  width: '130%',
                  height: '130%',
                  borderRadius: '50%',
                  background: 'radial-gradient(circle, var(--accent-gold) 0%, rgba(212, 163, 115, 0) 65%)',
                  filter: 'blur(35px)',
                  zIndex: 0
                }}
              />
              
              {/* Floating Hearts bursting from the mascot */}
              {[...Array(5)].map((_, i) => (
                <motion.div
                  key={i}
                  initial={{ opacity: 0, scale: 0, x: 0, y: 0 }}
                  animate={{ 
                    opacity: [0, 0.8, 0], 
                    scale: [0.5, 1.2, 1.5], 
                    x: (i % 2 === 0 ? 1 : -1) * (30 + Math.random() * 60), 
                    y: -40 - Math.random() * 80 
                  }}
                  transition={{ 
                    duration: 2.5 + Math.random(), 
                    repeat: Infinity, 
                    delay: i * 0.4,
                    ease: "easeOut"
                  }}
                  style={{
                    position: 'absolute',
                    color: 'var(--accent-terracotta)',
                    zIndex: 3,
                    filter: 'drop-shadow(0 0 10px rgba(217, 119, 106, 0.4))'
                  }}
                >
                  <svg width="28" height="28" viewBox="0 0 24 24" fill="currentColor" stroke="none">
                    <path d="M12 21.35l-1.45-1.32C5.4 15.36 2 12.28 2 8.5 2 5.42 4.42 3 7.5 3c1.74 0 3.41.81 4.5 2.09C13.09 3.81 14.76 3 16.5 3 19.58 3 22 5.42 22 8.5c0 3.78-3.4 6.86-8.55 11.54L12 21.35z"/>
                  </svg>
                </motion.div>
              ))}

              {/* Mascot floating towards the user (no background) */}
              <motion.img 
                animate={{ scale: [1, 1.15, 1], y: [0, -10, 0] }}
                transition={{ repeat: Infinity, duration: 3.5, ease: "easeInOut" }}
                src={MascotHugImg} 
                alt="Mascot Hug" 
                style={{ 
                  width: '240px', 
                  height: 'auto', 
                  WebkitMaskImage: 'radial-gradient(circle at center, black 45%, transparent 70%)',
                  maskImage: 'radial-gradient(circle at center, black 45%, transparent 70%)',
                  zIndex: 2,
                  position: 'relative'
                }} 
              />
            </div>
            
            <motion.h2 
              animate={{ opacity: [0.65, 1, 0.65], textShadow: ["0 0 10px rgba(217, 119, 106, 0.2)", "0 0 25px rgba(217, 119, 106, 0.65)", "0 0 10px rgba(217, 119, 106, 0.2)"] }}
              transition={{ repeat: Infinity, duration: 2.5, ease: "easeInOut" }}
              style={{ 
                color: 'var(--accent-terracotta)', 
                marginTop: '45px',
                fontStyle: 'italic',
                fontWeight: '500',
                letterSpacing: '0.8px',
                fontSize: '26px'
              }}
            >
              Sending Warmth<span className="animated-dots"></span>
            </motion.h2>
          </motion.div>
        )}
      </AnimatePresence>

      
</div>
  );
};

export default Chats;
