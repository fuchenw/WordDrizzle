import React, { useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db, addBookToLibrary } from '../services/db';
import { Book as BookIcon, Upload, Trash2, BookOpen } from 'lucide-react';
import { Book } from '../types';
import Button from './Button';
import {bookContentHash} from '../services/bookIdentity';

interface LibraryProps {
  onOpenBook: (book: Book) => void;
}

const Library: React.FC<LibraryProps> = ({ onOpenBook }) => {
  const books = useLiveQuery(() => db.books.toArray());
  const [isUploading, setIsUploading] = useState(false);

  const handleFileUpload = async (event: React.ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    if (!file) return;

    event.target.value = '';
    const isEpub = file.type === "application/epub+zip" || file.name.toLowerCase().endsWith('.epub');
    if (!isEpub) {
      alert("Please upload a valid EPUB file.");
      return;
    }

    setIsUploading(true);
    try {
      const hash = await bookContentHash(await file.arrayBuffer());
      const existing = await db.books.where('hash').equals(hash).first();
      // Preserve an old record (and every reading position/bookmark) when a
      // legacy filename-size identity actually contains these same bytes.
      const legacy = existing ? undefined : await db.books.where('hash').equals(`${file.name}-${file.size}`).first();
      if (existing || (legacy && await bookContentHash(legacy.data) === hash)) {
        alert("Book already exists in library.");
        return;
      }

      // Basic metadata extraction would happen here.
      // For MVP, using filename.
      await addBookToLibrary(file, hash, file.name.replace('.epub', ''), 'Unknown Author', '');
    } catch (e) {
      console.error("Upload failed", e);
      alert("Failed to upload book.");
    } finally {
      setIsUploading(false);
    }
  };

  const handleDelete = async (e: React.MouseEvent, id: number) => {
    e.stopPropagation();
    if (confirm("Are you sure you want to delete this book?")) {
      await db.books.delete(id);
    }
  };

  return (
    <div className="max-w-5xl mx-auto p-6">
      <div className="flex justify-between items-center mb-8">
        <div>
          <h1 className="text-3xl font-bold text-gray-900 tracking-tight">Library</h1>
          <p className="text-gray-500 mt-1">Your local collection</p>
        </div>
        <div className="relative">
          <input
            type="file"
            accept=".epub"
            disabled={isUploading}
            onChange={handleFileUpload}
            className="hidden"
            id="epub-upload"
          />
          <label htmlFor="epub-upload">
            <Button as="span" className="cursor-pointer gap-2">
              <Upload size={16} />
              {isUploading ? 'Importing...' : 'Import EPUB'}
            </Button>
          </label>
        </div>
      </div>

      {!books ? <p role="status">Loading books…</p> : books.length === 0 ? (
        <div className="text-center py-20 bg-gray-50 rounded-xl border-2 border-dashed border-gray-200">
          <BookIcon size={48} className="mx-auto text-gray-300 mb-4" />
          <h3 className="text-lg font-medium text-gray-900">No books yet</h3>
          <p className="text-gray-500 mb-6">Import an EPUB file to start reading with WordDrizzle.</p>
          <label htmlFor="epub-upload">
             <span className="text-blue-600 hover:text-blue-700 cursor-pointer font-medium">Upload your first book</span>
          </label>
        </div>
      ) : (
        <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-6">
          {books.map((book) => (
            <div
              key={book.id}
              onClick={() => onOpenBook(book)}
              className="group relative bg-white rounded-xl shadow-sm border border-gray-200 overflow-hidden hover:shadow-md transition-shadow cursor-pointer flex flex-col h-full"
            >
              <div className="h-40 bg-gradient-to-br from-slate-100 to-slate-200 flex items-center justify-center">
                 <BookIcon size={48} className="text-slate-400 opacity-50 group-hover:scale-110 transition-transform duration-300" />
              </div>
              <div className="p-4 flex-1 flex flex-col">
                <h3 className="font-semibold text-gray-900 line-clamp-2 mb-1">{book.title}</h3>
                <p className="text-sm text-gray-500 mb-4">{book.author}</p>

                <div className="mt-auto flex justify-between items-center">
                   <div className="text-xs font-medium text-blue-600 flex items-center gap-1">
                      {book.lastCfi ? 'Continue Reading' : 'Start Reading'}
                   </div>
                   <button
                    aria-label={`Delete ${book.title}`}
                    onClick={(e) => book.id && handleDelete(e, book.id)}
                    className="p-2 text-gray-400 hover:text-red-500 transition-colors rounded-full hover:bg-red-50"
                   >
                     <Trash2 size={16} />
                   </button>
                </div>
              </div>
            </div>
          ))}
        </div>
      )}
    </div>
  );
};

export default Library;
