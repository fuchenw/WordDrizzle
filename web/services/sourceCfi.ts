import { EpubCFI } from 'epubjs';

// The reading DOM is decorated with injected ruby/gloss elements. Save only
// the source CFI, not the transient decorated DOM path (used for highlights).
// Capture once per original text node before any replacements.
type Point = { base: any; path: { steps: any[]; terminal: any }; offset: number };
const origins = new WeakMap<Text, Point>();
const entry = (value: string): any => new EpubCFI(value);
const key = (base: any, steps: any[]) => JSON.stringify([base.steps, steps]);
export function rememberSourceText(node: Text, makeCfi: (range: Range) => string) {
  try {
    const range = node.ownerDocument.createRange();
    range.setStart(node, 0); range.collapse(true);
    const parsed = entry(makeCfi(range));
    if (parsed.range || parsed.path.terminal.offset !== 0) return;
    origins.set(node,{base: parsed.base, path: parsed.path, offset: 0});
  } catch { /* No verified source position is better than a guessed one. */ }
}
export function inheritSourceText(source: Text, replacement: Text, offset: number) {
  const origin=origins.get(source);
  if(origin) origins.set(replacement,{...origin,offset:origin.offset+offset});
}
export function sourceRangeCfi(range: Range): string|undefined {
  if(range.collapsed || range.startContainer.nodeType!==3 || range.endContainer.nodeType!==3) return;
  const a=origins.get(range.startContainer as Text),b=origins.get(range.endContainer as Text);
  if(!a||!b||key(a.base,[])!==key(b.base,[]))return;
  const start={steps:a.path.steps,terminal:{offset:a.offset+range.startOffset,assertion:null}};
  const end={steps:b.path.steps,terminal:{offset:b.offset+range.endOffset,assertion:null}};
  const cfi:any=new EpubCFI();
  cfi.base=a.base;cfi.range=true;
  const common=[];
  // Mirror epub.js's range serializer: retain terminal text steps on each arm.
  for(let i=0;i<Math.min(start.steps.length-1,end.steps.length);i++){
    if(!cfi.equalStep(start.steps[i],end.steps[i]))break;
    common.push(start.steps[i]);
  }
  cfi.path={steps:common,terminal:null};
  cfi.start={...start,steps:start.steps.slice(common.length)};
  cfi.end={...end,steps:end.steps.slice(common.length)};
  return cfi.toString();
}
export function sourceWordCfi(rb:Element):string|undefined {
  const text=rb.firstChild;
  if(!text||text.nodeType!==3)return;
  const range=rb.ownerDocument.createRange();
  range.selectNodeContents(text);
  return sourceRangeCfi(range);
}
export function sourceStartCfi(cfi:string):string {
  const parsed=entry(cfi);
  parsed.collapse(true);
  return parsed.toString();
}
// Locate the exact original start inside the now-decorated document. This is
// deliberately not a text search, and neither the title nor lemma is a locator.
export function decoratedSourceStart(doc:Document,cfi:string):Range|undefined {
  try {
    const parsed=entry(sourceStartCfi(cfi));
    const sought=key(parsed.base,parsed.path.steps),offset=parsed.path.terminal.offset;
    const iterator=doc.createTreeWalker(doc.body,NodeFilter.SHOW_TEXT);
    while(iterator.nextNode()){
      const node=iterator.currentNode as Text,origin=origins.get(node);
      if(!origin||key(origin.base,origin.path.steps)!==sought)continue;
      if(offset>=origin.offset&&offset<origin.offset+node.length){
        const range=doc.createRange();range.setStart(node,offset-origin.offset);range.collapse(true);return range;
      }
    }
  }catch{/* Fail closed */}
}
