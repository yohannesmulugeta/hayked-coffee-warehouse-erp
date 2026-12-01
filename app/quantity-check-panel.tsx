"use client";

import Link from "next/link";
import { FormEvent, useEffect, useState } from "react";
import { loadQuantityCheck, submitQuantityCheck, type QuantityCheck, type QuantityStage } from "@/lib/quantity-checks";
import { createSupabaseClient } from "@/lib/supabase/client";
import { netCoffeeWeight, operationUrl } from "@/lib/operation-records";

type ExitTransport = { vehicle_plate?: string | null; trailer_plate?: string | null; driver_name?: string | null;
  gross_weight_kg?: number | null; vehicle_tare_weight_kg?: number | null; empty_bag_weight_kg?: number | null };

export function QuantityCheckPanel({ stage, referenceId, expectedKg, expectedBags,
  measuredKg, measuredBags, canRecord = false, refreshKey = 0, onChanged, transport,
}: { stage: QuantityStage; referenceId: string; expectedKg: number; expectedBags: number;
  measuredKg?: number; measuredBags?: number; canRecord?: boolean; refreshKey?: number;
  onChanged?: () => void | Promise<void>; transport?: ExitTransport;
}) {
  const [check, setCheck] = useState<QuantityCheck | null>(null);
  const [declaredKg, setDeclaredKg] = useState("");
  const [declaredBags, setDeclaredBags] = useState("");
  const [actualBags, setActualBags] = useState("");
  const [gross, setGross] = useState(String(transport?.gross_weight_kg ?? ""));
  const [vehicle, setVehicle] = useState(String(transport?.vehicle_tare_weight_kg ?? ""));
  const [bagsWeight, setBagsWeight] = useState(String(transport?.empty_bag_weight_kg ?? ""));
  const [evidence, setEvidence] = useState("");
  const [reason, setReason] = useState("");
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const [loading, setLoading] = useState(true);
  const exitNet = gross !== "" && vehicle !== "" && bagsWeight !== ""
    ? netCoffeeWeight(Number(gross), Number(vehicle), Number(bagsWeight)) : null;
  const shortageKg = exitNet !== null && Number(declaredKg) > 0
    ? Math.round((Number(declaredKg) - exitNet) * 1000) / 1000 : null;
  useEffect(() => {
    let active = true;
    void loadQuantityCheck(stage, referenceId).then(value => { if (active) setCheck(value); })
      .catch(e => { if (active) setMessage(e instanceof Error ? e.message : "Quantity check unavailable."); })
      .finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, [stage, referenceId, refreshKey]);

  async function record(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy) return;
    const form = new FormData(event.currentTarget);
    setBusy(true); setMessage("");
    try {
      if (stage === "DISPATCH_EXIT") {
        if (exitNet === null) throw new Error("The weighing breakdown must produce a positive net coffee weight.");
        const { error } = await createSupabaseClient().rpc("submit_dispatch_exit", {
          p_dispatch_id: referenceId,
          p_transport: { truckPlate: String(form.get("truckPlate")), trailerPlate: String(form.get("trailerPlate") ?? ""),
            driverName: String(form.get("driverName")), grossWeightKg: Number(gross), vehicleTareWeightKg: Number(vehicle), emptyBagWeightKg: Number(bagsWeight),
            documentBags: Number(declaredBags), documentKg: Number(declaredKg) },
          p_bags: Number(actualBags), p_evidence: evidence, p_difference_reason: reason.trim() || null,
        });
        if (error) throw new Error(error.message);
      } else {
        await submitQuantityCheck({ stage, referenceId,
          expectedKg: stage === "ARRIVAL" ? Number(declaredKg) : null,
          expectedBags: stage === "ARRIVAL" ? Number(declaredBags) : null,
          measuredKg: measuredKg ?? expectedKg, measuredBags: measuredBags ?? expectedBags,
          evidenceReference: evidence, differenceReason: reason,
        });
      }
      setCheck(await loadQuantityCheck(stage, referenceId));
      setMessage("Handover submitted. An independent reviewer checks the complete record in the Approval Center.");
      await onChanged?.();
    } catch (e) { setMessage(e instanceof Error ? e.message : "The handover could not be submitted."); }
    finally { setBusy(false); }
  }
  if (loading) return <p role="status">Loading verification status…</p>;
  if (check && check.status !== "REJECTED") return <section className="quantity-check-panel">
    <h3>{check.status === "PENDING" ? "Awaiting independent review" : "Quantity review recorded"}</h3>
    <p>Planned {Number(check.expected_bags).toLocaleString()} bags / {Number(check.expected_kg).toLocaleString()} kg.
      Recorded {Number(check.measured_bags).toLocaleString()} bags / {Number(check.measured_kg).toLocaleString()} kg.</p>
    <Link className="secondary-button" href={operationUrl("QUANTITY_CHECK", check.id)}>Open complete handover and evidence</Link>
    {message && <p role="status">{message}</p>}
  </section>;
  if (!canRecord) return message ? <p role="alert">{message}</p> : null;
  return <section className="quantity-check-panel"><h3>{stage === "DISPATCH_EXIT" ? "Record actual loading and exit weights" : "Record quantity evidence"}</h3>
    <p>Approved quantity {expectedBags} bags / {expectedKg.toLocaleString()} kg.</p>
    {check?.status === "REJECTED" && <p role="status">Returned for correction. {check.decision_note}</p>}
    <form className="form-grid compact" onSubmit={record}>
      {stage === "ARRIVAL" && <><label>Delivery document bags<input required type="number" min="1" value={declaredBags} onChange={e => setDeclaredBags(e.target.value)} /></label>
        <label>Delivery document weight (kg)<input required type="number" min="0.001" step="0.001" value={declaredKg} onChange={e => setDeclaredKg(e.target.value)} /></label></>}
      {stage === "DISPATCH_EXIT" && <>
        <label>Dispatch document bags<input required type="number" min="1" step="1" value={declaredBags} onChange={e => setDeclaredBags(e.target.value)} /></label>
        <label>Dispatch document total (kg)<input required type="number" min="0.001" step="0.001" value={declaredKg} onChange={e => setDeclaredKg(e.target.value)} /></label>
        <label>Truck plate<input name="truckPlate" required defaultValue={transport?.vehicle_plate ?? ""} /></label>
        <label>Trailer plate<input name="trailerPlate" defaultValue={transport?.trailer_plate ?? ""} /></label>
        <label>Driver<input name="driverName" required defaultValue={transport?.driver_name ?? ""} /></label>
        <label>Actual loaded bags<input required type="number" min="1" step="1" value={actualBags} onChange={e => setActualBags(e.target.value)} /></label>
        <label>Loaded gross weight (kg)<input required type="number" min="0.001" step="0.001" value={gross} onChange={e => setGross(e.target.value)} /></label>
        <label>Empty vehicle weight (kg)<input required type="number" min="0" step="0.001" value={vehicle} onChange={e => setVehicle(e.target.value)} /></label>
        <label>Empty bags weight (kg)<input required type="number" min="0" step="0.001" value={bagsWeight} onChange={e => setBagsWeight(e.target.value)} /></label>
        <label>Net coffee weight (kg)<input readOnly value={exitNet?.toLocaleString() ?? "Check weights"} /></label>
        {shortageKg !== null && actualBags !== "" && <p className="wide dispatch-variance" data-level={shortageKg >= 100 ? "red" : shortageKg >= 50 ? "yellow" : "green"} aria-live="polite">
          {shortageKg === 0 ? "Weight matches" : `${Math.abs(shortageKg).toLocaleString()} kg ${shortageKg > 0 ? "shortage" : "overage"}`}
          {" · "}Measured minus document bags {Number(actualBags) - Number(declaredBags)}
        </p>}
      </>}
      <label>Scale / count evidence reference<input required minLength={3} value={evidence} onChange={e => setEvidence(e.target.value)} /></label>
      <label className="wide">Difference / correction explanation<textarea value={reason} onChange={e => setReason(e.target.value)} /></label>
      <button className="primary-button" disabled={busy}>{busy ? "Submitting…" : "Submit handover for review"}</button>
    </form>
    {message && <p role="status">{message}</p>}
  </section>;
}
