"""Generate the structural schema; the executable reference adds semantic checks."""
import json
from pathlib import Path
hash_id={"type":"string","pattern":"^[0-9a-f]{64}$"}
event={"type":"string","pattern":"^(?:[0-9a-f]{32}|[0-9a-f]{64})$"}
def num(lo=0,hi=9007199254740991): return {"type":"integer","minimum":lo,"maximum":hi}
def nullable(s):return {"anyOf":[s,{"type":"null"}]}
def txt(n):return {"type":"string","minLength":1,"maxLength":n}
def enum(*values):return {"enum":list(values)}
def record(**kw):return {"type":"object","properties":kw,"required":list(kw),"additionalProperties":False}
def arr(item):return {"type":"array","maxItems":100000,"items":item}
at=nullable(num(0,253402300799999))
schema={"$schema":"https://json-schema.org/draft/2020-12/schema","title":"WordDrizzle Learning V3",**record(
 format_version={"const":3},
 terms=arr(record(id=hash_id,kind=enum("word","phrase"),text=txt(1024))),
 sentences=arr(record(id=hash_id,term_id=hash_id,text=txt(32768),source_title=nullable(txt(1024)),created_at_ms=at)),
 rating_events=arr(record(id=event,term_id=hash_id,at_ms=at,rating=enum("1","2","3","4","5","w","i"),kind=enum("rating","review","snapshot"))),
 lookup_baselines=arr(record(term_id=hash_id,count=num())),
 lookup_events=arr(record(id=event,term_id=hash_id,at_ms=at,count=num(1))),
 reading_events=arr(record(id=event,at_ms=at,day=nullable({"type":"string","pattern":"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"}),utc_offset_min=nullable(num(-840,840)),duration_ms=num(0,86400000),chars_read=num())),
 favorite_events=arr(record(id=event,sentence_id=hash_id,at_ms=at,favorite={"type":"boolean"})),
 sentence_deletions=arr(record(sentence_id=hash_id))
)}
Path(__file__).with_name('learning-v3.schema.json').write_text(json.dumps(schema,indent=2)+'\n')
