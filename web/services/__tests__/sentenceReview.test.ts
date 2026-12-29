import { test } from 'node:test';
import assert from 'node:assert/strict';
import { makeTerm,makeSentence } from '../learning';
import { selectReviewSentence,sentenceContainsTerm } from '../sentenceReview';
test('sentence review matches actual target or lemma, not substring or fabricated examples',()=>{
  assert.ok(sentenceContainsTerm('dog','The dogs run.'));
  assert.ok(!sentenceContainsTerm('cat','Open the catalogue.'));
  assert.ok(sentenceContainsTerm('take off','We take\u00a0off now.'));
  assert.ok(!sentenceContainsTerm('take off','We overtake office workers.'));
  assert.ok(sentenceContainsTerm('café','A CAFÉ is nearby.'));
  assert.ok(sentenceContainsTerm('dog','x '.repeat(600)+'dog.'));
});
test('sentence review chooses live favorite or latest, keeps unknown source and rejects deleted/wrong term',()=>{
  const term=makeTerm('dog'),other=makeTerm('river');
  const first=makeSentence(term.id,'The dogs run.','Book',1);
  const fresh=makeSentence(term.id,'A dog plays.',null,3);
  const absent=makeSentence(term.id,'Unrelated words.','Other',5);
  const wrong=makeSentence(other.id,'The dog and the river.','Wrong',9);
  const list=[first,fresh,absent,wrong];
  assert.equal(selectReviewSentence('dog',list,new Set())?.id,fresh.id);
  assert.equal(selectReviewSentence('dog',list,new Set(),new Set([first.id]))?.id,first.id);
  assert.equal(selectReviewSentence('dog',list,new Set([first.id]),new Set([first.id]))?.source_title,null);
  assert.equal(selectReviewSentence('dog',list,new Set([first.id,fresh.id])),undefined);
  assert.equal(selectReviewSentence('dog',[],new Set()),undefined);
});
