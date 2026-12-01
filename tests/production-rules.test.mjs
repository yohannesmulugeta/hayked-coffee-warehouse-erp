import assert from "node:assert/strict";
import test from "node:test";
import { allowanceBasis, calculateInputAllowance, buildReconciliationLines, isSabiaSource } from "../app/production-rules.ts";
import { evaluateOutputCompletion, validateProcessingRequest, validateProcessingRequestLines } from "../app/processing-workflow.ts";
import { canPrintDocument } from "../app/document-milestones.ts";

test("single and mixed inputs use the confirmed kg allowances", () => {
  assert.equal(calculateInputAllowance([{lot:"raw",kg:1000,basis:"UNPROCESSED"}]).allowedKg,210);
  assert.equal(calculateInputAllowance([{lot:"washed",kg:1000,basis:"PROCESSED"}]).allowedKg,25);
  assert.equal(calculateInputAllowance([{lot:"reject",kg:1000,basis:"REJECT"}]).allowedKg,80);
  const result = calculateInputAllowance([{lot:"raw",kg:1000,basis:"UNPROCESSED"},{lot:"processed",kg:500,basis:"PROCESSED"},{lot:"reject",kg:200,basis:"REJECT"}]);
  assert.equal(result.allowedKg,238.5);
  assert.equal(result.inputKg,1700);
  assert.equal(allowanceBasis("ARRIVAL","WASHED"),"PROCESSED");
  assert.equal(allowanceBasis("ACCEPTED_PROCESSED","UNWASHED_UG"),"PROCESSED");
  assert.equal(allowanceBasis("CLIENT_REJECT","WASHED"),"REJECT");
  assert.throws(()=>calculateInputAllowance([{lot:"bad",kg:NaN,basis:"REJECT"}]),/Invalid/);
  assert.throws(()=>calculateInputAllowance([{lot:"bad",kg:100,basis:"REJECT",rate:Infinity}]),/Invalid/);
});
const line = (category, quantityKg, extra={}) => ({ category,quantityKg,coffeeType:"WASHED",grade:"Grade 2",preparation:"Export",bagCount:1,bagWeightKg:null,warehouseSection:"A",certifications:[],weighingReference:"",evidencePath:"",reason:"",...extra });
test("reconciliation retains physical output, computes the difference and shares reject evidence", () => {
  const result = buildReconciliationLines(1000,[line("ACCEPTED_CLIENT_COFFEE",900),line("CLIENT_REJECT",50)],"Reject A","WEIGH-1","Dust",line("PROCESS_LOSS",0));
  assert.equal(result.difference,50);
  assert.equal(result.lines.at(-1).quantityKg,50);
  assert.equal(result.lines[1].warehouseSection,"Reject A");
  assert.equal(evaluateOutputCompletion(1000,"Washed",result.lines,false,80).valid,true);
  assert.equal(evaluateOutputCompletion(1000,"Washed",result.lines,false,25).valid,false);
  assert.equal(evaluateOutputCompletion(1000,"Washed",result.lines,true,25).valid,true);
  const overweight = buildReconciliationLines(1000,[line("ACCEPTED_CLIENT_COFFEE",1001)],"R","S-1","",line("PROCESS_LOSS",0));
  assert.equal(overweight.difference,-1);
  assert.equal(evaluateOutputCompletion(1000,"Washed",overweight.lines,false,25).valid,false);
});
test("Sabia rejects arrival stock, processed stock, other owners, and other clients", () => {
  const source={client_id:"client-1",ownership_type:"CLIENT",lot_category:"CLIENT_REJECT"};
  assert.equal(isSabiaSource(source,"client-1"),true);
  assert.equal(isSabiaSource(source,"client-2"),false);
  for (const lot_category of ["ARRIVAL","ACCEPTED_PROCESSED","OTHER"]) assert.equal(isSabiaSource({...source,lot_category},"client-1"),false);
  assert.equal(isSabiaSource({...source,ownership_type:"HAYKED"},"client-1"),false);
  const input={lotDatabaseId:"lot-1",preparationType:"Sabia",coffeeType:"Washed",requestedBags:1,requestedKg:60,sourceType:"ARRIVAL"};
  assert.equal(validateProcessingRequestLines([input],"Sabia").valid,false);
  assert.equal(validateProcessingRequestLines([{...input,sourceType:"REJECT"}],"Sabia").valid,true);
});
test("expected output remains separate and cannot exceed processing input", () => {
  const request={client:"Client",lot:"LOT",requestedKg:1000,requestedBags:10,requester:"Recorder",approver:"Manager",product:"Export coffee",expectedCoffeeType:"Washed Guji",expectedGrade:"Grade 2",expectedKg:900};
  assert.equal(validateProcessingRequest(request).valid,true);
  assert.equal(validateProcessingRequest({...request,expectedKg:1001}).valid,false);
  assert.equal(validateProcessingRequest({...request,expectedGrade:""}).valid,false);
});
test("ECX papers require a verified departure and reversed transfers cannot print", () => {
  assert.equal(canPrintDocument("ECX_TRANSFER","IN_TRANSIT",{gate_exit_status:"PENDING"}),false);
  assert.equal(canPrintDocument("ECX_TRANSFER","IN_TRANSIT",{gate_exit_status:"LEGACY"}),false);
  assert.equal(canPrintDocument("ECX_TRANSFER","IN_TRANSIT",{gate_exit_status:"VERIFIED"}),true);
  assert.equal(canPrintDocument("ECX_TRANSFER","RECEIVED",{gate_exit_status:"VERIFIED"},false,"exit"),true);
  assert.equal(canPrintDocument("ECX_TRANSFER","REVERSED",{gate_exit_status:"VERIFIED"}),false);
});
