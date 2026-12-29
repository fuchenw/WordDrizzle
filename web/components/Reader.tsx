import {useReading} from '../services/reading';
import {Preferences,Speak} from './Preferences';
import {themes} from '../services/readerStyles';
import {normalizeTerm as normalizeWordKey} from '../services/learning';
import React, { useEffect, useRef, useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { ReactReader, ReactReaderStyle } from 'react-reader';
import { Annotation, Book, DictEntry, KnownWordStatus, KnownWordsMap, UserSettings } from '../types';
import {
  recordLookup,
  db,
  getLearningWordsByBook,
  getUserSettings,
  syncWordVocabStatus,
  updateBookProgress,
  updateUserSettings
} from '../services/db';
import { exportVocabCsv } from '../services/export';
import { applyWordDecoration, processNode, truncateDefinition, extractSentenceContext } from '../services/textProcessor';
import { FrequencyTable, getFrequencyRank, hasFrequencyEntries, loadDictionary, loadFrequencyTable } from '../services/dictionary';
import { getStarDictStatus, loadStarDict, lookupStarDictDefinition } from '../services/stardict';
import { ArrowLeft, Bookmark, Download, Highlighter, Languages, X } from 'lucide-react';
import { AVAILABLE_STARDICTS, DEFAULT_SETTINGS } from '../constants';
import Button from './Button';
import { applyDocumentSettings, KNOWN_STATUS_OPTIONS } from '../services/readerStyles';
import { scheduleRubyLayout } from '../services/rubyLayout';
import { bookContentHash } from '../services/bookIdentity';
import { sourceRangeCfi, sourceWordCfi, sourceStartCfi, decoratedSourceStart } from '../services/sourceCfi';
import { selectionText, extractSelectionWord, extractSelectionContext, trimSelectionRange, getNonWhitespaceRanges } from '../services/selection';

interface ReaderProps {
  book: Book;
  onBack: () => void;
  corpusCfi?:string;
}

const PROCESS_PAGE_RANGE = 15;
const SELECTION_POPUP_DELAY_MS = 500;

const Reader: React.FC<ReaderProps> = ({ book, onBack, corpusCfi }) => {
  // epubjs works best with 'undefined' or a string CFI for initial location.
  const [location, setLocation] = useState<string | number | undefined>(corpusCfi ? sourceStartCfi(corpusCfi) : book.lastCfi || undefined);
  const pendingCorpusJump=useRef(corpusCfi);
  const hashPromise=useRef<Promise<string|undefined>|null>(null);
  if(!hashPromise.current)hashPromise.current=bookContentHash(book.data).catch(()=>undefined);
  const knownWordsRef = useRef<KnownWordsMap>({});
  const knownWordsAppliedRef = useRef<{ map:KnownWordsMap; mode:number; version: number; level: number; dictionary: Record<string, DictEntry> | null; frequencyTable: FrequencyTable | null; rendition: any } | null>(null);
  const [rendition, setRendition] = useState<any>(null);
  const [selectedWord, setSelectedWord] = useState<{ word: string; rect: DOMRect; context: string; surface?: string; sourceCfi?:string } | null>(null);
  const [selectedPhrase, setSelectedPhrase] = useState<{ text: string; cfiRange: string; word: string; context: string; sourceCfi?:string } | null>(null);
  const [selectedDefinition, setSelectedDefinition] = useState<string | null>(null);
  const [definitionStatus, setDefinitionStatus] = useState<'idle' | 'loading' | 'ready' | 'empty' | 'error'>('idle');
  const [bookSource, setBookSource] = useState<string | ArrayBuffer | null>(null);
  // Reload the merged wordbook only on open and bulk/settings changes.
  // The active reader applies individual commits directly to its mounted documents.
  const snapshot = useLiveQuery(()=>db.settings.get('default').then(row=>row??null),[]);
  const [settings,loadSettings]=useState<UserSettings>(DEFAULT_SETTINGS);
  const [ready,setReady]=useState(false);
  useEffect(()=>{
    let active=true;
    if(snapshot!==undefined) getUserSettings().then(value=>{
      if(!active)return;
      knownWordsRef.current=value.knownWords;
      settingsRef.current=value;
      loadSettings(value);
      setReady(true);
    });
    return ()=>{ active=false; };
  },[snapshot]);
  const activity=useReading();
  const [panel,setPanel]=useState('');
  const marks=useLiveQuery(()=>db.bookmarks.where('bookId').equals(book.id).toArray(),[book.id],[]);
  const cfi=typeof location==='string'?location:'';
  const currentMark=marks.find(m=>m.cfi===cfi);
  async function toggleMark(){
    if(currentMark)return db.bookmarks.delete(currentMark.id);
    const contents=rendition?.getContents()?.[0];
    const sample:string[]=[];
    for(const el of contents?.document.querySelectorAll('.dialect-rb')??[]){
      const rect=el.getBoundingClientRect();
      if(rect.left>=0&&rect.left<contents.window.innerWidth&&rect.top>=0&&rect.top<contents.window.innerHeight)sample.push(el.textContent);
      if(sample.length>=12)break;
    }
    const title=sample.join(' ').slice(0,40)||book.title;
    await db.bookmarks.add({bookId:book.id,cfi,title,note:'',createdAt:Date.now()});
  }
  const settingsRef = useRef(settings);
  const prevSettingsRef = useRef<UserSettings | null>(null);
  const hoveredWordRef = useRef<string | null>(null);
  const toastTimerRef = useRef<number | null>(null);
  const selectionTimerRef = useRef<number | null>(null);
  const selectionPendingRef = useRef<{ text: string; cfiRange: string; doc: Document; word: string; context: string; sourceCfi?:string } | null>(null);
  const isSelectingRef = useRef(false);
  const [toastMessage, setToastMessage] = useState<string | null>(null);
  const [isProcessing, setIsProcessing] = useState(false);
  const processingCountRef = useRef(0);
  const [dictionary, setDictionary] = useState<Record<string, DictEntry> | null>(null);
  const dictionaryRef = useRef<Record<string, DictEntry> | null>(null);
  const [frequencyTable, setFrequencyTable] = useState<FrequencyTable | null>(null);
  const frequencyTableRef = useRef<FrequencyTable | null>(null);
  const renditionRef = useRef<any>(null);
  const bookIdRef = useRef<number | undefined>(book.id);
  const currentSectionIndexRef = useRef<number | null>(null);
  const [isDictionaryLoading, setIsDictionaryLoading] = useState(true);
  const [sectionPageInfo, setSectionPageInfo] = useState<{ page: number; total: number } | null>(null);
  const [bookPageInfo, setBookPageInfo] = useState<{ page: number; total: number } | null>(null);
  const [pageMode, setPageMode] = useState<'section' | 'book'>('section');
  const bookLocationsReadyRef = useRef(false);
  const bookLocationsGeneratingRef = useRef(false);
  const lastLocationRef = useRef<any>(null);
  const annotations = useLiveQuery(
    () => (book.id ? db.annotations.where('bookId').equals(book.id).toArray() : Promise.resolve([])),
    [book.id]
  );
  const annotationsRef = useRef<Annotation[]>([]);
  const appliedAnnotations = useRef(new Set<string>());
  const phraseHighlightMapRef = useRef(new Map<string, { status: KnownWordStatus; ranges: string[] }>());

  useEffect(() => {
    settingsRef.current = settings;
  }, [settings]);

  useEffect(() => {
    knownWordsRef.current = settings.knownWords || {};
  }, [settings.knownWords]);

  useEffect(() => {
    annotationsRef.current = annotations || [];
  }, [annotations]);

  useEffect(() => {
    dictionaryRef.current = dictionary;
  }, [dictionary]);

  useEffect(() => {
    frequencyTableRef.current = frequencyTable;
  }, [frequencyTable]);

  useEffect(() => {
    renditionRef.current = rendition;
  }, [rendition]);

  useEffect(() => {
    bookIdRef.current = book.id;
  }, [book.id]);

  useEffect(() => {
    if (!rendition || !rendition.on) return;
    const handleRelocated = (currentLocation: any) => {
      lastLocationRef.current = currentLocation;
      const index = currentLocation?.start?.index;
      if (typeof index === 'number') {
        currentSectionIndexRef.current = index;
      }
      const displayed = currentLocation?.start?.displayed;
      if (displayed && typeof displayed.page === 'number' && typeof displayed.total === 'number') {
        setSectionPageInfo({ page: displayed.page, total: displayed.total });
      } else {
        setSectionPageInfo(null);
      }
      const nextBookPage = resolveBookPageInfo(currentLocation);
      if (nextBookPage) {
        setBookPageInfo(nextBookPage);
      } else if (!bookLocationsReadyRef.current) {
        setBookPageInfo(null);
      }
    };
    rendition.on('relocated', handleRelocated);
    return () => {
      if (rendition?.off) {
        rendition.off('relocated', handleRelocated);
      }
    };
  }, [rendition]);

  useEffect(() => {
    return () => {
      if (toastTimerRef.current) {
        window.clearTimeout(toastTimerRef.current);
      }
      if (selectionTimerRef.current) {
        window.clearTimeout(selectionTimerRef.current);
      }
    };
  }, []);

  useEffect(() => {
    window.addEventListener('keydown', handleKeyDown);
    return () => {
      window.removeEventListener('keydown', handleKeyDown);
    };
  }, []);

  useEffect(() => {
    appliedAnnotations.current.clear();
    phraseHighlightMapRef.current.clear();
  }, [book.id]);

  useEffect(() => {
    setSectionPageInfo(null);
    setBookPageInfo(null);
    setPageMode('section');
    bookLocationsReadyRef.current = false;
    bookLocationsGeneratingRef.current = false;
    lastLocationRef.current = null;
  }, [book.id]);

  useEffect(() => {
    if(pageMode!=='book')return;
    const locations = rendition?.book?.locations;
    if (!locations) return;
    const total = getLocationsTotal(locations);
    if (total > 0) {
      bookLocationsReadyRef.current = true;
      const currentLocation = lastLocationRef.current || rendition.location;
      const nextBookPage = resolveBookPageInfo(currentLocation);
      if (nextBookPage) {
        setBookPageInfo(nextBookPage);
      }
      return;
    }
    if (bookLocationsGeneratingRef.current) return;
    bookLocationsGeneratingRef.current = true;
    let cancelled = false;
    locations
      .generate(1600)
      .then(() => {
        if (cancelled) return;
        bookLocationsReadyRef.current = true;
        const currentLocation = lastLocationRef.current || rendition.location;
        const nextBookPage = resolveBookPageInfo(currentLocation);
        if (nextBookPage) {
          setBookPageInfo(nextBookPage);
        }
      })
      .catch(() => {})
      .finally(() => {
        bookLocationsGeneratingRef.current = false;
      });
    return () => {
      cancelled = true;
    };
  }, [rendition, book.id,pageMode]);

  useEffect(() => {
    let active = true;
    setIsDictionaryLoading(true);
    Promise.all([loadDictionary(), loadFrequencyTable()]).then(([data, freq]) => {
      if (!active) return;
      setDictionary(data);
      setFrequencyTable(freq);
      setIsDictionaryLoading(false);
    });
    return () => {
      active = false;
    };
  }, []);

  // Normalize book data for ReactReader (ArrayBuffer or URL)
  useEffect(() => {
    let active = true;
    const loadBookSource = async () => {
      const data = book.data as unknown;
      if (data instanceof ArrayBuffer) {
        if (active) setBookSource(data);
        return;
      }
      if (data instanceof Uint8Array || ArrayBuffer.isView(data)) {
        const buffer = new Uint8Array(data.buffer, data.byteOffset, data.byteLength).slice().buffer;
        if (active) setBookSource(buffer);
        return;
      }
      if (data instanceof Blob) {
        const buffer = await data.arrayBuffer();
        if (active) setBookSource(buffer);
        return;
      }
      if (typeof data === 'string') {
        if (active) setBookSource(data);
        return;
      }
      if (active) setBookSource(null);
    };
    loadBookSource();
    return () => {
      active = false;
    };
  }, [book.data]);

  const locationChanged = (epubcifi: string | number) => {
    if (epubcifi === undefined || epubcifi === null) return;
    if (typeof epubcifi === 'string' && epubcifi.trim() === '') return;
    activity.current(epubcifi===location?0:Math.round(innerWidth*innerHeight/480));
    setLocation(epubcifi);
    if (book.id && typeof epubcifi === 'string') {
      updateBookProgress(book.id, epubcifi);
    }
  };

  const handleWordClick = (word: string, rect: DOMRect, context: string, surface?: string, sourceCfi?:string) => {
    setSelectedPhrase(null);
    activity.current();
    void hashPromise.current.then(bookHash=>recordLookup(word,{context,bookId:bookIdRef.current,bookTitle:book.title,bookHash,sourceCfi}));
    setSelectedWord({ word, rect, context, surface, sourceCfi });
  };

  const showToast = (message: string) => {
    setToastMessage(message);
    if (toastTimerRef.current) {
      window.clearTimeout(toastTimerRef.current);
    }
    toastTimerRef.current = window.setTimeout(() => {
      setToastMessage(null);
    }, 1500);
  };

  const fallbackCopyToClipboard = (value: string) => {
    const text = value.trim();
    if (!text) return;
    try {
      const textarea = document.createElement('textarea');
      textarea.value = text;
      textarea.style.position = 'fixed';
      textarea.style.opacity = '0';
      textarea.style.pointerEvents = 'none';
      textarea.style.left = '-9999px';
      document.body.appendChild(textarea);
      textarea.select();
      document.execCommand('copy');
      document.body.removeChild(textarea);
    } catch (error) {
      // Ignore clipboard failures (permissions or unsupported APIs).
    }
  };

  const copyTextToClipboard = (value: string) => {
    const text = value.trim();
    if (!text) return;
    if (navigator?.clipboard?.writeText) {
      navigator.clipboard.writeText(text).catch(() => fallbackCopyToClipboard(text));
      return;
    }
    fallbackCopyToClipboard(text);
  };

  const clearSelectionTimer = () => {
    if (selectionTimerRef.current) {
      window.clearTimeout(selectionTimerRef.current);
      selectionTimerRef.current = null;
    }
  };

  const schedulePhrasePopup = () => {
    if (isSelectingRef.current) return;
    clearSelectionTimer();
    selectionTimerRef.current = window.setTimeout(() => {
      const pending = selectionPendingRef.current;
      if (!pending) return;
      selectionPendingRef.current = null;
      setSelectedWord(null);
      activity.current();
      void hashPromise.current.then(bookHash=>recordLookup(pending.text.replace(/\s+/g,' '),{context:pending.context,bookId:bookIdRef.current,bookTitle:book.title,cfi:pending.cfiRange,bookHash,sourceCfi:pending.sourceCfi}));
      setSelectedPhrase({
        text: pending.text,
        cfiRange: pending.cfiRange,
        word: pending.word,
        context: pending.context,sourceCfi:pending.sourceCfi
      });
      copyTextToClipboard(pending.text);
      pending.doc.getSelection()?.removeAllRanges();
    }, SELECTION_POPUP_DELAY_MS);
  };

  const isKnownStatusKey = (key: string): key is KnownWordStatus => {
    return ['1', '2', '3', '4', '5', 'w', 'i'].includes(key);
  };

  const getLocationsTotal = (locations: any) => {
    if (!locations) return 0;
    if (typeof locations.length === 'function') {
      const length = locations.length();
      return length > 0 ? length : 0;
    }
    if (typeof locations.length === 'number') {
      return locations.length > 0 ? locations.length : 0;
    }
    if (typeof locations.total === 'number' && locations.total > 0) {
      return locations.total + 1;
    }
    return 0;
  };

  const resolveBookPageInfo = (currentLocation: any) => {
    const locations = renditionRef.current?.book?.locations;
    const cfi = currentLocation?.start?.cfi;
    if (!locations || !cfi) return null;
    const total = getLocationsTotal(locations);
    if (!total) return null;
    let locIndex = -1;
    try {
      locIndex = typeof locations.locationFromCfi === 'function'
        ? locations.locationFromCfi(cfi)
        : -1;
    } catch (error) {
      locIndex = -1;
    }
    if (typeof locIndex !== 'number' || locIndex < 0) return null;
    return { page: Math.min(locIndex + 1, total), total };
  };

  const extractHoveredLearning = (word: string):{context:string;sourceCfi?:string} => {
    for(const contents of renditionRef.current?.getContents?.()??[]){
      const doc:Document=contents.document;
      const hovered=doc?.querySelector<HTMLElement>('.dialect-word:hover');
      if(!hovered||hovered.dataset.word!==word)continue;
      const rb=hovered.querySelector<HTMLElement>('.dialect-rb');
      if(rb)return {context:extractSentenceContext(doc,hovered,rb),sourceCfi:sourceWordCfi(rb)};
    }
    return {context:''};
  };

  const updateKnownWordStatus = async (
    word: string,
    status: KnownWordStatus,
    meta?: { translation?: string; context?: string; cfi?: string; sourceCfi?:string }
  ) => {
    activity.current();
    const raw=word;
    word=normalizeWordKey(word.replace(/\s+/g,' '));
    const rawDefinition = meta?.translation ?? dictionaryRef.current?.[word]?.definition ?? '';
    const translation = truncateDefinition(rawDefinition).replace(/,/g, '，');
    const hovered=meta?.context===undefined?extractHoveredLearning(word):undefined;
    const context=(meta?.context??hovered?.context??'').trim();
    const bookHash=await hashPromise.current;
    await syncWordVocabStatus(raw, status, {
      cfi:meta?.cfi,bookTitle:book.title,bookHash,sourceCfi:meta?.sourceCfi??hovered?.sourceCfi,
      translation,
      context,
      bookId: bookIdRef.current
    });
    Object.defineProperty(knownWordsRef.current,word,{value:status,enumerable:true,writable:true,configurable:true});
    if(meta?.cfi) applyPhraseAnnotations();
    else for(const contents of renditionRef.current?.getContents()??[]){
      const doc:Document=contents.document;
      let resize=false;
      doc.querySelectorAll<HTMLElement>('.dialect-word[data-word="'+CSS.escape(word)+'"]').forEach(ruby=>{
        const before=ruby.childElementCount;
        const current=settingsRef.current;
        applyWordDecoration(ruby,status,dictionaryRef.current?.[word],current.userLevel,current.glossHideMode,frequencyTableRef.current);
        resize ||= before!==ruby.childElementCount;
      });
      if(resize)scheduleOverlapUpdate(doc);
    }
    showToast(`Marked ${word} -> ${status}`);
  };

  const toggleSettingByKey = async (key: 'showRuby' | 'showHighlights' | 'showKnownHighlights') => {
    await updateUserSettings(current => ({ [key]: !current[key] }));
  };

  const resolveShortcutAction = (key: string) => {
    const current = settingsRef.current;
    const shortcuts: Array<[string, 'showRuby' | 'showHighlights' | 'showKnownHighlights']> = [
      [current.shortcutShowRuby, 'showRuby'],
      [current.shortcutShowHighlights, 'showHighlights'],
      [current.shortcutShowKnownHighlights, 'showKnownHighlights']
    ];
    const normalized = key.toLowerCase();
    for (const [shortcut, action] of shortcuts) {
      if (typeof shortcut !== 'string') continue;
      const trimmed = shortcut.trim().toLowerCase();
      if (trimmed && trimmed === normalized) {
        return action;
      }
    }
    return null;
  };

  const handleKeyDown = (event: KeyboardEvent) => {
    const target = event.target as HTMLElement | null;
    if (
      target &&
      (target.tagName === 'INPUT' ||
        target.tagName === 'TEXTAREA' ||
        target.isContentEditable)
    ) {
      return;
    }
    const key = event.key.toLowerCase();
    const word = hoveredWordRef.current;
    const shortcutAction = resolveShortcutAction(key);
    if (shortcutAction && !(word && isKnownStatusKey(key))) {
      event.preventDefault();
      toggleSettingByKey(shortcutAction);
      return;
    }
    if (!word) return;
    if (!isKnownStatusKey(key)) return;
    event.preventDefault();
    updateKnownWordStatus(word, key);
  };

  const getContentsSectionIndex = (contents: any) => {
    if (typeof contents?.sectionIndex === 'number') return contents.sectionIndex;
    if (typeof contents?.section?.index === 'number') return contents.section.index;
    return null;
  };

  const getNearbyContents = (contentsList: any[]) => {
    const currentIndex = currentSectionIndexRef.current;
    if (currentIndex === null || currentIndex === undefined) return contentsList;
    return contentsList.filter((contents) => {
      const sectionIndex = getContentsSectionIndex(contents);
      if (sectionIndex === null) return true;
      return Math.abs(sectionIndex - currentIndex) <= PROCESS_PAGE_RANGE;
    });
  };

  const scheduleOverlapUpdate = (doc: Document) => {
    const view = doc.defaultView;
    if (!view) return;
    if (doc.body && doc.body.dataset.keyBound !== '1') {
      doc.body.dataset.keyBound = '1';
      doc.addEventListener('keydown', handleKeyDown);
    }
    if (doc.body && doc.body.dataset.selectionBound !== '1') {
      doc.body.dataset.selectionBound = '1';
      doc.addEventListener('mousedown', () => {
        isSelectingRef.current = true;
        selectionPendingRef.current = null;
        clearSelectionTimer();
      });
      doc.addEventListener('mouseup', () => {
        isSelectingRef.current = false;
        const selection = doc.getSelection();
        if (!selection || selection.isCollapsed || !selection.toString().trim()) {
          selectionPendingRef.current = null;
          clearSelectionTimer();
          return;
        }
        schedulePhrasePopup();
      });
    }
    scheduleRubyLayout(doc, hoveredWordRef);
  };

  const applyPhraseAnnotationsToContents = (contents: any, options?: { force?: boolean }) => {
    const currentRendition = renditionRef.current;
    const list = annotationsRef.current;
    if (!currentRendition || !contents || !list?.length) return;
    list.forEach((annotation) => {
      const status = knownWordsRef.current[normalizeWordKey(annotation.text.replace(/\s+/g,' '))] || annotation.status;
      const existing = phraseHighlightMapRef.current.get(annotation.cfiRange);
      if (!status) {
        if (existing && currentRendition.annotations?.remove) {
          existing.ranges.forEach((rangeCfi) => {
            currentRendition.annotations.remove(rangeCfi, 'highlight');
            appliedAnnotations.current.delete(rangeCfi);
          });
          phraseHighlightMapRef.current.delete(annotation.cfiRange);
        }
        return;
      }
      if(!options?.force && existing?.status===status)return;
      const spine = getContentsSectionIndex(contents);
      const step = annotation.cfiRange.match(/^epubcfi\(\/6\/(\d+)/);
      if(step && spine!==null && Number(step[1])!==2*(spine+1)) return;
      let range: Range | null = null;
      try {
        range = contents.range(annotation.cfiRange);
      } catch (error) {
        range = null;
      }
      if (!range) return;
      const shouldRefresh = options?.force || !existing || existing.status !== status;
      if (!shouldRefresh) return;
      if (existing && currentRendition.annotations?.remove) {
        existing.ranges.forEach((rangeCfi) => {
          currentRendition.annotations.remove(rangeCfi, 'highlight');
          appliedAnnotations.current.delete(rangeCfi);
        });
      }
      const segments = getNonWhitespaceRanges(range, contents.document);
      if (!segments.length) return;
      const nextRanges: string[] = [];
      segments.forEach((segment) => {
        let segmentCfi = '';
        try {
          segmentCfi = contents.cfiFromRange(segment);
        } catch (error) {
          segmentCfi = '';
        }
        if (!segmentCfi) return;
        if (!appliedAnnotations.current.has(segmentCfi)) {
          currentRendition.annotations.add(
            'highlight',
            segmentCfi,
            {},
            undefined,
            `phrase-highlight-known-${status}`
          );
          appliedAnnotations.current.add(segmentCfi);
        }
        nextRanges.push(segmentCfi);
      });
      if (nextRanges.length > 0) {
        phraseHighlightMapRef.current.set(annotation.cfiRange, {
          status,
          ranges: nextRanges
        });
      }
    });
  };

  const applyPhraseAnnotations = (options?: { force?: boolean }) => {
    const currentRendition = renditionRef.current;
    if (!currentRendition) return;
    const contentsList = currentRendition.getContents ? currentRendition.getContents() : [];
    contentsList.forEach((contents: any) => {
      applyPhraseAnnotationsToContents(contents, options);
    });
  };

  const processDocument = (contents: any) => {
    const doc = contents.document;
    const body = doc.body;
    applyDocumentSettings(doc, settingsRef.current);
    const dictionaryMap = dictionaryRef.current;
    if (!dictionaryMap || body.dataset.decorating) return;
    body.dataset.decorating="1";
    processingCountRef.current += 1;
    setIsProcessing(true);
    window.requestAnimationFrame(async () => {
      try {
        if (!doc.defaultView) return;
        await processNode(
          body,
          knownWordsRef.current,
          settingsRef.current.userLevel,
          doc,
          dictionaryMap,
          handleWordClick, settingsRef.current.glossHideMode, frequencyTableRef.current,
          (range)=>contents.cfiFromRange(range)
        );
        if(!doc.defaultView)return;
        const jump=pendingCorpusJump.current;
        if(jump){
          const target=decoratedSourceStart(doc,jump);
          if(target){
            pendingCorpusJump.current=undefined;
            const runtimeCfi=contents.cfiFromRange(target);
            void renditionRef.current?.display(runtimeCfi);
          }
        }
        scheduleOverlapUpdate(doc);
        applyPhraseAnnotationsToContents(contents, { force: true });
      } finally {
        processingCountRef.current = Math.max(0, processingCountRef.current - 1);
        if (processingCountRef.current === 0) {
          setIsProcessing(false);
        }
      }
    });
  };

  useEffect(() => {
    if (!rendition) return;

    // Register styles immediately
    rendition.themes.default({
      'rt': { 'font-family': 'sans-serif', 'opacity': '0.9' },
      '.dialect-word': { 'cursor': 'pointer' },
      '.dialect-word:hover .dialect-rb': { 'filter': 'brightness(0.95)' }
    });

    const handleContent = (contents: any) => {
      processDocument(contents);
    };

    rendition.hooks.content.register(handleContent);

    const handleSelected = (cfiRange: string, contents: any) => {
      const selection = contents.window.getSelection();
      const text = selectionText(contents.document,selection).replace(/[\x00-\x08\x0b\x0c\x0e-\x1f]/g,'').trim();
      if(text?.length>512){showToast('Select up to 512 characters');return;}
      if (!text) return;
      const word = extractSelectionWord(text);
      if (!word) return;
      const context = selection ? extractSelectionContext(contents.document, selection) : text;
      let nextCfiRange = cfiRange;
      let sourceCfi:string|undefined;
      if (selection && selection.rangeCount > 0 && contents.cfiFromRange) {
        const range = selection.getRangeAt(0);
        const trimmed = trimSelectionRange(range, contents.document);
        nextCfiRange = contents.cfiFromRange(trimmed);
        sourceCfi = sourceRangeCfi(trimmed);
      }
      selectionPendingRef.current = { text, cfiRange: nextCfiRange, doc: contents.document, word, context, sourceCfi };
      if (!isSelectingRef.current) {
        schedulePhrasePopup();
      }
    };

    rendition.on('selected', handleSelected);

    return () => {
      rendition.hooks.content.deregister(handleContent);
      if (rendition?.off) {
        rendition.off('selected', handleSelected);
      }
    };
  }, [rendition]);

  useEffect(() => {
    if (!dictionary || !rendition) return;
    const contentsList = rendition.getContents ? rendition.getContents() : [];
    const nearbyContents = getNearbyContents(contentsList);
    nearbyContents.forEach((contents: any) => {
      processDocument(contents);
    });
  }, [dictionary, rendition]);

  useEffect(() => {
    if (!dictionary || !rendition) return;
    const version = settings.knownWordsUpdatedAt ?? 0;
    const applied = knownWordsAppliedRef.current;
    if (applied && applied.mode===settings.glossHideMode && applied.version === version && applied.level === settings.userLevel && applied.dictionary === dictionary && applied.frequencyTable === frequencyTable && applied.rendition === rendition) {
      return;
    }
    knownWordsAppliedRef.current = { map:settings.knownWords,mode:settings.glossHideMode,version, level: settings.userLevel, dictionary, frequencyTable, rendition };
    const knownMap = settings.knownWords;
    const full=!applied||applied.mode!==settings.glossHideMode||applied.level!==settings.userLevel||applied.dictionary!==dictionary||applied.frequencyTable!==frequencyTable||applied.rendition!==rendition;
    const changed=full?[]:[...new Set([...Object.keys(knownMap),...Object.keys(applied.map)])].filter(k=>knownMap[k]!==applied.map[k]);
    if(!full&&!changed.length)return;
    const selector=full||changed.length>10?'.dialect-word':changed.map(k=>'.dialect-word[data-word="'+CSS.escape(k)+'"]').join(',');
    for(const contents of rendition.getContents()){
      const doc:Document=contents.document;
      let resize=false;
      doc.querySelectorAll<HTMLElement>(selector).forEach(ruby=>{
        const word=ruby.dataset.word;
        const before=ruby.childElementCount;
        applyWordDecoration(ruby,Object.hasOwn(knownMap,word)?knownMap[word]:undefined,dictionary[word],settings.userLevel,settings.glossHideMode,frequencyTable);
        resize ||= before!==ruby.childElementCount;
      });
      if(resize)scheduleOverlapUpdate(doc);
    }
  }, [dictionary, frequencyTable, rendition, settings.knownWordsUpdatedAt, settings.userLevel,settings.glossHideMode]);

  useEffect(() => {
    const lookupWord = selectedWord?.word || selectedPhrase?.text;
    const allowFallback = !selectedPhrase;
    if (!lookupWord) {
      setSelectedDefinition(null);
      setDefinitionStatus('idle');
      return;
    }
    setSelectedDefinition(null);
    const entry = AVAILABLE_STARDICTS.find((dict) => dict.id === settings.activeDictionaryId);
    if (!entry) {
      setSelectedDefinition(null);
      setDefinitionStatus('empty');
      return;
    }
    let active = true;
    const runLookup = async () => {
      try {
        const status = getStarDictStatus(entry.id);
        if (status === 'error') {
          setDefinitionStatus('error');
          return;
        }
        setDefinitionStatus('loading');
        if (status !== 'ready') {
          await loadStarDict(entry);
        }
        if (!active) return;
        const definition = await lookupStarDictDefinition(entry, lookupWord, { allowFallback });
        if (!active) return;
        if (definition) {
          setSelectedDefinition(definition);
          setDefinitionStatus('ready');
        } else {
          setSelectedDefinition(null);
          setDefinitionStatus('empty');
        }
      } catch (error) {
        if (!active) return;
        setSelectedDefinition(null);
        setDefinitionStatus('error');
      }
    };
    runLookup();
    return () => {
      active = false;
    };
  }, [selectedWord, selectedPhrase, settings.activeDictionaryId]);

  useEffect(() => {
    if (!rendition || !annotations?.length) return;
    applyPhraseAnnotations();
  }, [annotations, rendition, settings.knownWordsUpdatedAt]);

  useEffect(() => {
    if (!rendition) return;
    const prevSettings = prevSettingsRef.current;
    const prevFontSize = prevSettings?.translationFontSize ?? DEFAULT_SETTINGS.translationFontSize;
    const nextFontSize = settings.translationFontSize ?? DEFAULT_SETTINGS.translationFontSize;
    const shouldUpdateOverlap =
      settings.showRuby &&
      (!prevSettings ||
        (prevSettings.showRuby !== settings.showRuby && settings.showRuby) ||
        prevFontSize !== nextFontSize);
    prevSettingsRef.current = settings;
    const contentsList = rendition.getContents ? rendition.getContents() : [];
    const nearbyContents = getNearbyContents(contentsList);
    nearbyContents.forEach((contents: any) => {
      const doc = contents.document;
      applyDocumentSettings(doc, settings);
      if (shouldUpdateOverlap) {
        scheduleOverlapUpdate(doc);
      }
    });
  }, [rendition,settings.readerTheme,settings.showRuby,settings.showHighlights,settings.showKnownHighlights,
    settings.translationFontSize,settings.translationColor,settings.highlightColors.join(),settings.knownHighlightColors.join()]);

  const closePopup = () => {
    setSelectedWord(null);
    setSelectedPhrase(null);
  };

  const handleSetKnownStatus = async (status: KnownWordStatus) => {
    const entry = selectedWord?.word || selectedPhrase?.text;
    if (!entry) return;
    await updateKnownWordStatus(entry, status, {
      cfi:selectedPhrase?.cfiRange,sourceCfi:selectedWord?.sourceCfi??selectedPhrase?.sourceCfi,
      translation: popupDefinition,
      context: popupContext
    });
    closePopup();
  };

  const handleExportBookVocab = async () => {
    if (!book.id) return;
    const words = await getLearningWordsByBook(book.id);
    if (!words.length) {
      alert('No words to export for this book.');
      return;
    }
    const safeTitle = book.title.replace(/[^a-z0-9]+/gi, '_').replace(/^_+|_+$/g, '') || `book_${book.id}`;
    const fileName = `worddrizzle_${safeTitle.toLowerCase()}_${new Date().toISOString().slice(0, 10)}.csv`;
    exportVocabCsv(words.map(w=>({...w,bookTitle:w.bookTitle||book.title})), fileName);
  };

  const toggleSetting = async (key: 'showRuby' | 'showHighlights' | 'showKnownHighlights') => {
    await toggleSettingByKey(key);
  };

  const popupWord = selectedWord?.word || selectedPhrase?.text || '';
  const useFrequencyTable = !!selectedWord && hasFrequencyEntries(frequencyTable);
  const popupRank = useFrequencyTable
    ? getFrequencyRank(selectedWord.surface || popupWord, frequencyTable)
    : dictionary?.[popupWord]?.rank;
  const popupContext = selectedWord?.context || selectedPhrase?.context || '';
  const fallbackDefinition = dictionary?.[popupWord]?.definition || '';
  const popupDefinition = selectedDefinition || fallbackDefinition;
  const showDefinitionLoading = definitionStatus === 'loading' && !popupDefinition;
  const showDefinitionError = definitionStatus === 'error' && !popupDefinition;
  const showDefinitionEmpty = definitionStatus === 'empty' && !popupDefinition;
  const activePageInfo = pageMode === 'book' ? bookPageInfo : sectionPageInfo;
  const pageLabel = pageMode === 'book' ? 'Book' : 'Section';
  const pageDisplay = activePageInfo ? `${activePageInfo.page} / ${activePageInfo.total}` : '-- / --';
  const shouldShowPageInfo = Boolean(sectionPageInfo || bookPageInfo);

  if (!bookSource || !ready) {
    return (
      <div className="h-screen flex items-center justify-center bg-white">
        <div className="animate-pulse flex flex-col items-center">
          <div className="h-4 w-48 bg-gray-200 rounded mb-4"></div>
          <div className="text-gray-400 text-sm">Loading Book...</div>
        </div>
      </div>
    );
  }

  return (
    <div className="reader-shell h-screen flex flex-col bg-white" style={{'--paper':themes[settings.readerTheme][0],'--ink':themes[settings.readerTheme][1]} as React.CSSProperties}>
      {panel&&<aside className="reader-panel">
        <button className="float-right" onClick={()=>setPanel('')}>Close</button>
        {panel==='theme'?<Preferences settings={settings}/>:<>
          <h3 className="font-bold">Bookmarks</h3>
          {marks.map(m=><div key={m.id} className="border-t py-3">
            <button onClick={()=>{rendition.display(m.cfi);setPanel('')}}>{m.title} ↗</button>
            <input className="block text-slate-800 border my-1" placeholder="Note" defaultValue={m.note} onBlur={e=>db.bookmarks.update(m.id,{note:e.target.value})}/>
            <small>{new Date(m.createdAt).toLocaleString()}</small> <button onClick={()=>db.bookmarks.delete(m.id)}>Delete</button>
          </div>)}</>}
      </aside>}
      {/* Header */}
      <div className="h-14 border-b border-gray-200 flex items-center justify-between px-1 sm:px-4 bg-white z-10">
        <button onClick={onBack} aria-label="Back to library" className="p-2 hover:bg-gray-100 rounded-full text-gray-600">
          <ArrowLeft size={20} />
        </button>
        <h2 className="font-serif font-medium text-gray-800 truncate max-w-md hidden sm:block">{book.title}</h2>
        <div className="flex gap-1 sm:gap-2 text-sm sm:text-base">
          <button
            onClick={()=>setPanel(panel==='theme'?'':'theme')}>Aa</button>
          <button disabled={!cfi} onClick={toggleMark} title="Toggle bookmark">{currentMark?'★':'☆'}</button>
          <button onClick={()=>setPanel(panel==='marks'?'':'marks')}>Bookmarks</button>
          <button
            onClick={() => toggleSetting('showRuby')}
            className={`p-2 rounded-full transition-colors ${settings.showRuby ? 'bg-blue-50 text-blue-700' : 'text-gray-600 hover:bg-gray-100'}`}
            title="Toggle translations"
            aria-pressed={settings.showRuby}
          >
            <Languages size={20} />
          </button>
          <button
            onClick={() => toggleSetting('showHighlights')}
            className={`p-2 rounded-full transition-colors ${settings.showHighlights ? 'bg-blue-50 text-blue-700' : 'text-gray-600 hover:bg-gray-100'}`}
            title="Toggle frequency highlights"
            aria-pressed={settings.showHighlights}
          >
            <Highlighter size={20} />
          </button>
          <button
            onClick={() => toggleSetting('showKnownHighlights')}
            className={`p-2 rounded-full transition-colors ${settings.showKnownHighlights ? 'bg-blue-50 text-blue-700' : 'text-gray-600 hover:bg-gray-100'}`}
            title="Toggle vocabulary highlights"
            aria-pressed={settings.showKnownHighlights}
          >
            <Bookmark size={20} />
          </button>
          <button
            onClick={handleExportBookVocab}
            className="p-2 hover:bg-gray-100 rounded-full text-gray-600"
            title="Export this book's vocabulary"
          >
            <Download size={20} />
          </button>
        </div>
      </div>

      {/* Reader Area - explicit styles to ensure height */}
      <div className="flex-1 relative overflow-hidden" style={{ height: 'calc(100vh - 3.5rem)' }}>
        <ReactReader
          readerStyles={{
            ...ReactReaderStyle,
            readerArea: { ...ReactReaderStyle.readerArea, backgroundColor: 'var(--paper)' },
            titleArea: { ...ReactReaderStyle.titleArea, color: 'var(--ink)', whiteSpace: 'nowrap', textOverflow: 'ellipsis', overflow: 'hidden' },
            arrow: { ...ReactReaderStyle.arrow, color: 'var(--ink)' },
            tocButtonBar: { ...ReactReaderStyle.tocButtonBar, background: 'var(--ink)' },
            tocArea: { ...ReactReaderStyle.tocArea, background: 'var(--paper)' },
            tocButtonExpanded: { ...ReactReaderStyle.tocButtonExpanded, background: 'var(--paper)' },
            tocAreaButton: { ...ReactReaderStyle.tocAreaButton, color: 'var(--ink)' }
          }}
          url={bookSource as string | ArrayBuffer}
          title={book.title}
          location={location as string | number}
          locationChanged={locationChanged}
          getRendition={(r) => setRendition(r)}
          epubOptions={{
            flow: 'paginated',
            manager: 'default'
          }}
        />
        {(isProcessing || isDictionaryLoading) && (
          <div className="absolute top-3 right-3 z-20 pointer-events-none">
            <div className="bg-white/90 border border-gray-200 shadow-sm rounded-lg px-3 py-2 text-xs text-gray-600 flex flex-col gap-2">
              <div className="flex items-center gap-2">
                <span className="h-2 w-2 rounded-full bg-blue-500 animate-pulse"></span>
                {isDictionaryLoading ? 'Loading dictionary...' : 'Processing text...'}
              </div>
              <div className="h-1 w-32 bg-gray-200 rounded overflow-hidden">
                <div className="h-full w-1/2 bg-blue-500 animate-pulse"></div>
              </div>
            </div>
          </div>
        )}
        {toastMessage && (
          <div className="absolute top-14 right-3 z-30 pointer-events-none">
            <div className="bg-white/90 border border-gray-200 shadow-sm rounded-md px-3 py-2 text-xs text-gray-700">
              {toastMessage}
            </div>
          </div>
        )}
        {shouldShowPageInfo && (
          <div className="absolute bottom-3 right-3 z-20">
            <button
              type="button"
              onClick={() => setPageMode((mode) => (mode === 'section' ? 'book' : 'section'))}
              className="bg-white/90 border border-gray-200 shadow-sm rounded-md px-3 py-1 text-xs text-gray-600 flex items-center gap-2 hover:bg-white"
              title={pageMode === 'book' ? 'Click to show section pages' : 'Click to show book pages'}
            >
              <span className="uppercase tracking-wide text-[10px] text-gray-400">{pageLabel}</span>
              <span>{pageDisplay}</span>
            </button>
          </div>
        )}
      </div>

      {/* Word Action Sheet / Modal */}
      {(selectedWord || selectedPhrase) && (
        <div className="fixed inset-0 z-50 flex items-end sm:items-center justify-center pointer-events-none">
          <div className="absolute inset-0 bg-black/20 pointer-events-auto" onClick={closePopup}></div>

          <div className="bg-white max-h-[85vh] overflow-auto break-words p-6 rounded-t-xl sm:rounded-xl shadow-xl w-full max-w-md pointer-events-auto transform transition-all m-4">
            <div className="flex justify-between items-start mb-4">
              <div>
                <h3 className="text-2xl font-serif font-bold text-gray-900 capitalize">{popupWord}</h3>
                {(useFrequencyTable || !!popupRank) && (
                  <p className="text-sm font-medium text-blue-800">词频 {popupRank ? '#' + popupRank : '未收录'}</p>
                )}
                <button onClick={()=>updateUserSettings({lookupFontSize:settings.lookupFontSize-1})}>A−</button> · <button onClick={()=>updateUserSettings({lookupFontSize:settings.lookupFontSize+1})}>A+</button>
                <Speak settings={settings} word={popupWord} context={popupContext}/>
                {popupContext && (
                  <p className="text-sm text-gray-500 mt-2 line-clamp-3">{popupContext}</p>
                )}
                <div className="mt-3">
                  {showDefinitionLoading && (
                    <p className="text-xs text-gray-400 mt-1">Loading dictionary...</p>
                  )}
                  {showDefinitionError && (
                    <p className="text-xs text-red-500 mt-1">No local definition available. You can still rate this word.</p>
                  )}
                  {showDefinitionEmpty && (
                    <p className="text-xs text-gray-400 mt-1">No definition found.</p>
                  )}
                  {popupDefinition && (
                    <p style={{fontSize:settings.lookupFontSize}} className="text-gray-500 italic mt-2 whitespace-pre-wrap">{popupDefinition}</p>
                  )}
                </div>
              </div>
              <button onClick={closePopup} className="text-gray-400 hover:text-gray-600">
                <X size={20} />
              </button>
            </div>

            <div className="flex flex-wrap gap-2 mt-6">
              {KNOWN_STATUS_OPTIONS.map((status) => (
                <Button
                  key={status}
                  variant="secondary"
                  size="sm"
                  className="w-10"
                  onClick={() => handleSetKnownStatus(status)}
                >
                  {status}
                </Button>
              ))}
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

export default Reader;
