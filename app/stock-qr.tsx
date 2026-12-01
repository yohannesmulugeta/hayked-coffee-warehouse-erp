"use client";

import Image from "next/image";
import { useEffect, useState } from "react";
import QRCode from "qrcode";

export function StockQR({ href, label }: { href: string; label: string }) {
  const [image, setImage] = useState("");
  useEffect(() => {
    let active = true;
    void QRCode.toDataURL(new URL(href, window.location.origin).href, { width: 180, margin: 1 })
      .then(value => { if (active) setImage(value); }).catch(() => { if (active) setImage(""); });
    return () => { active = false; };
  }, [href]);
  return image ? <Image src={image} alt={`Scan for ${label}`} width={150} height={150} unoptimized />
    : <p>Open the batch by its printed number.</p>;
}
