import React, { lazy, Suspense, useState } from 'react';
import { LayoutGrid, Settings as SettingsIcon } from 'lucide-react';
import Library from './components/Library';
import { Book } from './types';

import {useLiveQuery} from 'dexie-react-hooks';
import {db} from './services/db';
import {overdue} from './services/srs';
const Vocab=lazy(()=>import('./components/Vocab'));
const Stats=lazy(()=>import('./components/Stats'));
const Reader = lazy(() => import('./components/Reader'));
const Settings = lazy(() => import('./components/Settings'));
type View = 'library' | 'settings' | 'vocab' | 'stats' | {book:Book; corpusCfi?:string};

const App: React.FC = () => {
  const [view, setView] = useState<View>('library');
  const due=useLiveQuery(()=>typeof view==='object'?Promise.resolve(0):db.vocab.filter(w=>overdue(w)>=0).count(),[view],0);
  if (typeof view === 'object') {
    return <Reader key={view.book.id} book={view.book} corpusCfi={view.corpusCfi} onBack={() => setView(view.corpusCfi?'vocab':'library')} />;
  }

  return (
    <div className="min-h-screen bg-gray-50 text-gray-900 font-sans">
      {/* Navigation Bar */}
      <nav className="bg-white border-b border-gray-200 sticky top-0 z-30">
        <div className="max-w-5xl mx-auto px-4 sm:px-6 lg:px-8">
          <div className="flex justify-center sm:justify-between h-16">
            <div className="hidden sm:flex items-center">
              <span className="text-xl font-serif font-bold text-blue-700 flex items-center gap-2">
                 WordDrizzle
              </span>
            </div>
            <div className="flex items-center space-x-2 sm:space-x-4 whitespace-nowrap text-sm sm:text-base">
              <button
                onClick={() => setView('library')}
                className={`flex items-center px-3 py-2 rounded-md text-sm font-medium transition-colors ${view === 'library' ? 'bg-blue-50 text-blue-700' : 'text-gray-600 hover:text-gray-900 hover:bg-gray-100'}`}
              >
                <LayoutGrid size={18} className="hidden sm:block mr-2" />
                Library
              </button>
              <button onClick={()=>setView('vocab')}>Vocab <b className="text-blue-700">{due}</b></button>
              <button onClick={()=>setView('stats')}>Stats</button>
              <button
                onClick={() => setView('settings')}
                className={`flex items-center px-3 py-2 rounded-md text-sm font-medium transition-colors ${view === 'settings' ? 'bg-blue-50 text-blue-700' : 'text-gray-600 hover:text-gray-900 hover:bg-gray-100'}`}
              >
                <SettingsIcon size={18} className="hidden sm:block mr-2" />
                Data
              </button>
            </div>
          </div>
        </div>
      </nav>

      {/* Main Content */}
      <main>
        {view==='stats'&&<Stats/>}
        {view==='vocab'&&<Vocab onOpenCorpus={(book,corpusCfi)=>setView({book,corpusCfi})}/>}
        {view === 'library' && <Library onOpenBook={book=>setView({book})} />}
        {view === 'settings' && <Settings />}
      </main>
    </div>
  );
};

export default function Root() {
  return (
    <Suspense fallback={<p role="status" className="p-6">Loading…</p>}>
      <App />
    </Suspense>
  );
}
