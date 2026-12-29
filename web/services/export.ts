import { VocabWord } from '../types';

function iso(ms: number) {
  const date = new Date(ms);
  return Number.isFinite(date.getTime()) ? date.toISOString() : String(ms);
}
const escapeCsv = (value: string | number) =>
  /[",\r\n]/.test(String(value)) ? '"' + String(value).replace(/"/g, '""') + '"' : String(value);
export const csvRows = (words: VocabWord[], learning = false, stubborn = false, since = -1) =>
  words.filter(
    (w) =>
      (!learning || /^[1234]$/.test(w.rating)) &&
      (!stubborn || (w.lookupCount ?? 0) >= 2) &&
      (w.updatedAt ?? w.addedDate) > since
  );

export function csvText(words: VocabWord[]) {
  const rows = words.map((w) =>
    [
      w.word,
      w.rating,
      w.lookupCount ?? 0,
      w.translation || '',
      w.contextSentence || '',
      w.bookTitle || '',
      iso(w.updatedAt ?? w.addedDate)
    ]
      .map(escapeCsv)
      .join(',')
  );
  return (
    '\ufeffWord,Rating,LookupCount,Brief,ContextSentence,BookTitle,UpdatedAt\r\n' + rows.join('\r\n') + '\r\n'
  );
}

export const exportVocabCsv = (words: VocabWord[], fileName: string) => {
  const csvContent = csvText(words);
  const blob = new Blob([csvContent], { type: 'text/csv;charset=utf-8;' });
  const url = URL.createObjectURL(blob);
  const link = document.createElement('a');
  link.setAttribute('href', url);
  link.setAttribute('download', fileName);
  document.body.appendChild(link);
  link.click();
  document.body.removeChild(link);
  setTimeout(() => URL.revokeObjectURL(url), 1000);
};
