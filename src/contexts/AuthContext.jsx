import React, { createContext, useState, useEffect, useContext } from 'react';
import { supabase } from '../lib/supabase';
import { getDefaultAvatar } from '../utils/avatarCatalog';

const AuthContext = createContext();

// Public profile columns only; sensitive fields (dob, device_token, blocked_users) live in `profiles_private`.
const PROFILE_COLUMNS = 'id, first_name, age, country, gender, bio, avatar_url, current_mood, looking_for';

export const AuthProvider = ({ children }) => {
  const [session, setSession] = useState(null);
  const [user, setUser] = useState(null);
  const [profile, setProfile] = useState(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    // Get initial session
    supabase.auth.getSession().then(({ data: { session } }) => {
      setSession(session);
      setUser(session?.user ?? null);
      if (session?.user) {
        fetchProfile(session.user.id, session.user);
      }
      setLoading(false);
    }).catch((err) => {
      console.error("Auth session error:", err);
      setLoading(false);
    });

    // Listen for changes
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, session) => {
      setSession(session);
      setUser(session?.user ?? null);
      if (session?.user) {
        fetchProfile(session.user.id, session.user);
      } else {
        setProfile(null);
        setLoading(false);
      }
    });

    return () => subscription.unsubscribe();
  }, []);

  const fetchProfile = async (userId, currentUser = null) => {
    try {
      const { data, error } = await supabase
        .from('profiles')
        .select(PROFILE_COLUMNS)
        .eq('id', userId)
        .single();
        
      if (error && error.code !== 'PGRST116') {
        console.error('Error fetching profile:', error);
      }
      
      if (!data) {
        // Auto-create a profile with SSO data if available
        const u = currentUser || user;
        const meta = u?.user_metadata || {};
        
        let initialName = meta.given_name || meta.first_name || '';
        if (!initialName && (meta.full_name || meta.name)) {
          const parts = (meta.full_name || meta.name).trim().split(' ');
          initialName = parts[0] || '';
        }
        if (!initialName) {
          initialName = 'Dori User';
        }

        const initialAvatar = meta.avatar_url || meta.picture || 
          getDefaultAvatar({ gender: 'Non-binary' }).url;

        const { data: newProfile, error: insertError } = await supabase
          .from('profiles')
          .insert([
            {
              id: userId,
              first_name: initialName,
              age: 26,
              country: 'Worldwide',
              gender: 'Prefer not to say',
              avatar_url: initialAvatar
            }
          ])
          .select(PROFILE_COLUMNS)
          .single();
          
        if (!insertError && newProfile) {
          const { error: privError } = await supabase
            .from('profiles_private')
            .upsert({ id: userId, dob: '2000-01-01', blocked_users: [] }, { onConflict: 'id' });
          if (privError) console.error('Error creating private profile:', privError);

          setProfile({
            ...newProfile,
            dob: '2000-01-01',
            blocked_users: [],
          });
        } else {
          setProfile(null);
        }
      } else {
        const { data: privateData, error: privError } = await supabase
          .from('profiles_private')
          .select('dob, blocked_users')
          .eq('id', userId)
          .maybeSingle();

        if (privError) {
          console.error('Error fetching private profile:', privError);
        }

        setProfile({
          ...data,
          dob: privateData?.dob || null,
          blocked_users: Array.isArray(privateData?.blocked_users) ? privateData.blocked_users : [],
        });
      }
    } catch (err) {
      console.error(err);
    } finally {
      setLoading(false);
    }
  };

  const signOut = async () => {
    await supabase.auth.signOut();
  };

  return (
    <AuthContext.Provider value={{ session, user, profile, loading, signOut, fetchProfile }}>
      {children}
    </AuthContext.Provider>
  );
};

export const useAuth = () => useContext(AuthContext);
