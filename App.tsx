import React, { lazy, Suspense, useState } from 'react';
import { LayoutGrid, Settings as SettingsIcon } from 'lucide-react';
import Library from './components/Library';
import { Book } from './types';

const Reader = lazy(() => import('./components/Reader'));
const Settings = lazy(() => import('./components/Settings'));
type View = 'library' | 'settings' | Book;

const App: React.FC = () => {
  const [view, setView] = useState<View>('library');
  if (typeof view === 'object') {
    return <Reader book={view} onBack={() => setView('library')} />;
  }

  return (
    <div className="min-h-screen bg-gray-50 text-gray-900 font-sans">
      {/* Navigation Bar */}
      <nav className="bg-white border-b border-gray-200 sticky top-0 z-30">
        <div className="max-w-5xl mx-auto px-4 sm:px-6 lg:px-8">
          <div className="flex justify-between h-16">
            <div className="flex items-center">
              <span className="text-xl font-serif font-bold text-blue-700 flex items-center gap-2">
                 WordDrizzle
              </span>
            </div>
            <div className="flex items-center space-x-4">
              <button
                onClick={() => setView('library')}
                className={`flex items-center px-3 py-2 rounded-md text-sm font-medium transition-colors ${view === 'library' ? 'bg-blue-50 text-blue-700' : 'text-gray-600 hover:text-gray-900 hover:bg-gray-100'}`}
              >
                <LayoutGrid size={18} className="mr-2" />
                Library
              </button>
              <button
                onClick={() => setView('settings')}
                className={`flex items-center px-3 py-2 rounded-md text-sm font-medium transition-colors ${view === 'settings' ? 'bg-blue-50 text-blue-700' : 'text-gray-600 hover:text-gray-900 hover:bg-gray-100'}`}
              >
                <SettingsIcon size={18} className="mr-2" />
                Data
              </button>
            </div>
          </div>
        </div>
      </nav>

      {/* Main Content */}
      <main>
        {view === 'library' && <Library onOpenBook={setView} />}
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
