import type { UserSettings } from '../types';
export function localVoice(accent: string, synth = globalThis.speechSynthesis) {
  try {
    const voices = synth?.getVoices().filter((v) => v.localService && /^en([-_]|$)/i.test(v.lang)) ?? [];
    return voices.find((v) => v.lang.replace('_', '-').toLowerCase() === accent.toLowerCase()) ?? voices[0];
  } catch {
    return undefined;
  }
}
export function speak(text: string, settings: UserSettings) {
  try {
    const voice = localVoice(settings.speechAccent);
    const clean = Array.from(
      text
        .split(' | ')[0]
        .replace(/[\x00-\x20\x7f]+/g, ' ')
        .trim()
    )
      .slice(0, 240)
      .join('');
    if (!voice || !clean) return false;
    const utterance = new SpeechSynthesisUtterance(clean);
    utterance.voice = voice;
    utterance.lang = voice.lang;
    utterance.rate = settings.speechRate;
    speechSynthesis.cancel();
    speechSynthesis.speak(utterance);
    return true;
  } catch {
    return false;
  }
}

// A corpus card is a single original sentence, not the legacy joined context.
// Do not split literal " | " or speak another card; require an offline voice.
export function speakCorpusSentence(text:string,settings:UserSettings) {
  try {
    const voice=localVoice(settings.speechAccent);
    const clean=text.replace(/[\x00-\x20\x7f]+/g,' ').trim();
    if(!voice||!clean)return false;
    const utterance=new SpeechSynthesisUtterance(clean);
    utterance.voice=voice;utterance.lang=voice.lang;utterance.rate=settings.speechRate;
    speechSynthesis.cancel();speechSynthesis.speak(utterance);return true;
  } catch {return false;}
}
