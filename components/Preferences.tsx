import React, { useEffect, useState } from 'react';
import type { UserSettings } from '../types';
import { updateUserSettings as save } from '../services/db';
import { localVoice, speak } from '../services/speech';

export function Speak({
  settings,
  word,
  context
}: {
  settings: UserSettings;
  word: string;
  context?: string;
}) {
  const [ready, set] = useState(false);
  useEffect(() => {
    const refresh = () => set(Boolean(localVoice(settings.speechAccent)));
    refresh();
    const synth = globalThis.speechSynthesis;
    synth?.addEventListener?.('voiceschanged', refresh);
    return () => synth?.removeEventListener?.('voiceschanged', refresh);
  }, [settings.speechAccent]);
  return (
    <span
      className="flex gap-3 text-sm my-2"
      title={ready ? 'Offline speech' : 'Install a local English voice'}
    >
      {!ready && <small>Local English voice unavailable</small>}
      <button disabled={!ready} onClick={() => speak(word, settings)}>
        ▶ Word
      </button>
      {context && (
        <button disabled={!ready} onClick={() => speak(context, settings)}>
          ▶ Sentence
        </button>
      )}
    </span>
  );
}

export function Preferences({ settings: s }: { settings: UserSettings }) {
  return (
    <div className="grid gap-3 text-sm my-3">
      <label>
        Theme{' '}
        <select
          aria-label="Theme"
          value={s.readerTheme}
          onChange={(e) => save({ readerTheme: e.target.value as UserSettings['readerTheme'] })}
        >
          <option value="white">White</option>
          <option value="paper">Paper</option>
          <option value="night">Night</option>
        </select>
      </label>
      <label>
        Hide gloss for{' '}
        <select
          value={s.glossHideMode}
          onChange={(e) => save({ glossHideMode: +e.target.value as 0 | 1 | 2 })}
        >
          <option value="0">w / i</option>
          <option value="1">5 / w / i</option>
          <option value="2">3–5 / w / i</option>
        </select>
      </label>
      <label>
        Lookup size · {s.lookupFontSize}px{' '}
        <input
          type="range"
          min="12"
          max="24"
          value={s.lookupFontSize}
          onChange={(e) => save({ lookupFontSize: +e.target.value })}
        />
      </label>
      <label>
        Voice{' '}
        <select
          value={s.speechAccent}
          onChange={(e) => save({ speechAccent: e.target.value as UserSettings['speechAccent'] })}
        >
          <option>en-US</option>
          <option>en-GB</option>
        </select>
      </label>
      <label>
        Speed · {s.speechRate}×{' '}
        <input
          type="range"
          min=".7"
          max="1.3"
          step=".1"
          value={s.speechRate}
          onChange={(e) => save({ speechRate: +e.target.value })}
        />
      </label>
    </div>
  );
}
