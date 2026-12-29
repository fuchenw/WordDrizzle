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
