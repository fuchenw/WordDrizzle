import { VocabWord } from '../types';

const escapeCsv = (value: string) => `"${value.replace(/"/g, '""')}"`;

export const exportVocabCsv = (words: VocabWord[], fileName: string) => {
  const headers = ['Word', 'Translation', 'Context', 'Date'];
  const rows = words.map((word) => [
    word.word,
    word.translation || '',
    escapeCsv(word.contextSentence || ''),
    new Date(word.addedDate).toLocaleDateString()
  ]);

  const csvContent = [headers.join(','), ...rows.map((row) => row.join(','))].join('\n');
  const blob = new Blob([csvContent], { type: 'text/csv;charset=utf-8;' });
  const url = URL.createObjectURL(blob);
  const link = document.createElement('a');
  link.setAttribute('href', url);
  link.setAttribute('download', fileName);
  document.body.appendChild(link);
  link.click();
  document.body.removeChild(link);
  URL.revokeObjectURL(url);
};
