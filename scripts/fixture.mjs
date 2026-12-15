import JSZip from 'jszip';

function bookArchive() {
  const zip = new JSZip();
  zip.file('mimetype', 'application/epub+zip');
  zip.file('META-INF/container.xml', `<?xml version="1.0"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles><rootfile full-path="book/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>`);
  return zip;
}

export async function sampleBook() {
  const zip = bookArchive();
  zip.file('book/content.opf', `<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
    <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
      <dc:identifier id="id">sample-1</dc:identifier><dc:title>Morning Walk</dc:title><dc:language>en</dc:language>
    </metadata>
    <manifest>
      <item id="a" href="one.xhtml" media-type="application/xhtml+xml"/>
      <item id="b" href="two.xhtml" media-type="application/xhtml+xml"/>
    </manifest>
    <spine><itemref idref="a"/><itemref idref="b"/></spine>
  </package>`);
  for (const [name, title, body] of [
    ['one', 'Morning', 'The dogs walk along the river. A small boat moves slowly under the bridge.'],
    ['two', 'Evening', 'The sky turns dark. We walk home together.']
  ]) {
    zip.file('book/' + name + '.xhtml', `<html xmlns="http://www.w3.org/1999/xhtml"><head><title>${title}</title></head>
      <body><h1>${title}</h1><p>${body}</p></body></html>`);
  }
  return zip.generateAsync({ type: 'nodebuffer', compression: 'DEFLATE' });
}

// TOC and section files deliberately live in different folders. A section
// heading disagrees with its TOC label; two other sections have no TOC entry.
export async function tocBook(version) {
  const zip = bookArchive();
  const ncx = version === 2;
  const toc = ncx ? 'toc.ncx' : 'nav.xhtml';
  const first = '../text/open.xhtml#start';
  const second = '../text/./part%202.xhtml#mist';
  zip.file('book/content.opf', `<package xmlns="http://www.idpf.org/2007/opf" version="${version}.0" unique-identifier="id">
    <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
      <dc:identifier id="id">toc-${version}</dc:identifier><dc:title>The Coast</dc:title><dc:language>en</dc:language>
    </metadata>
    <manifest>
      <item id="links" href="toc/${toc}" ${ncx ? 'media-type="application/x-dtbncx+xml"' : 'media-type="application/xhtml+xml" properties="nav scripted"'}/>
      <item id="a" href="text/open.xhtml" media-type="application/xhtml+xml"/>
      <item id="b" href="text/part%202.xhtml" media-type="application/xhtml+xml"/>
      <item id="c" href="text/end.xhtml" media-type="application/xhtml+xml"/>
      <item id="d" href="text/tail.xhtml" media-type="application/xhtml+xml"/>
    </manifest>
    <spine${ncx ? ' toc="links"' : ''}><itemref idref="a"/><itemref idref="b"/><itemref idref="c"/><itemref idref="d"/></spine>
  </package>`);
  zip.file('book/toc/' + toc, ncx ? `<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
    <navMap><navPoint id="p1" playOrder="1"><navLabel><text>海岸序曲</text></navLabel><content src="${first}"/>
      <navPoint id="p2" playOrder="2"><navLabel><text>Mist &amp; Rain</text></navLabel><content src="${second}"/></navPoint>
    </navPoint></navMap></ncx>` :
    `<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
      <nav epub:type="landmarks"><ol><li><a href="${first}">Not the title</a></li></ol></nav>
      <nav epub:type="toc"><ol><li><a href="${first}">海岸序曲</a>
        <ol><li><a href="${second}"><span>Mist</span> &amp; Rain</a></li></ol>
      </li></ol></nav></body></html>`);
  const section = (name, body) => zip.file('book/text/' + name + '.xhtml',
    `<html xmlns="http://www.w3.org/1999/xhtml"><body>${body}</body></html>`);
  section('open', '<h1 id="start">Opening</h1>');
  // Fixed-width numbered rows make a reflow that resets or skips text observable.
  const rows = Array.from({ length: 65 }, (_, i) =>
    '<p>' + ('Row ' + (i + 1) + ': ' + 'Rain falls along the shore. '.repeat(4)).slice(0, 98) + '.</p>');
  section('part 2', '<div id="mist">' + rows.join('') + '</div>');
  section('end', '<h3>回到<span>港湾</span></h3><h1>Later heading</h1>');
  section('tail', '<p>' + '海'.repeat(11999) + '🌊End</p>');
  return zip.generateAsync({ type: 'nodebuffer', compression: 'DEFLATE' });
}
