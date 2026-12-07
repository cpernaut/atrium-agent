// The two mails of MT-1b, in Spanish (voseo), and how they are sent (Resend, D9).

export type Mail = { asunto: string; html: string; texto: string };

export function escapar(texto: string): string {
  return texto
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function fecha(iso: string): string {
  const d = new Date(iso);
  return d.toLocaleDateString("es-AR", {
    timeZone: "America/Argentina/Buenos_Aires",
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
  });
}

function plantilla(titulo: string, parrafos: string[], boton: string, link: string, pie: string): string {
  const cuerpo = parrafos.map((p) => `<p style="margin:0 0 16px">${p}</p>`).join("");
  return `<!doctype html><html lang="es"><body style="margin:0;padding:24px;background:#f5f3ef;font-family:Arial,Helvetica,sans-serif;color:#222">
<div style="max-width:520px;margin:0 auto;background:#fff;border-radius:8px;padding:32px">
<h1 style="font-size:20px;margin:0 0 20px">${titulo}</h1>${cuerpo}
<p style="margin:24px 0"><a href="${
    escapar(link)
  }" style="background:#1f3a5f;color:#fff;text-decoration:none;padding:12px 20px;border-radius:6px;display:inline-block">${boton}</a></p>
<p style="margin:0 0 8px;font-size:13px;color:#555">Si el botón no anda, copiá este link en el navegador:<br><span style="word-break:break-all">${
    escapar(link)
  }</span></p>
<p style="margin:16px 0 0;font-size:13px;color:#555">${pie}</p>
</div></body></html>`;
}

export function mailInvitacion(datos: { empresa: string; rol: string; link: string; vence: string }): Mail {
  const empresa = escapar(datos.empresa);
  const como = datos.rol === "admin" ? "como administrador/a" : "como usuario/a";
  const hasta = fecha(datos.vence);
  return {
    asunto: `Te invitaron a ${datos.empresa} en Atrium Studio`,
    html: plantilla(
      `Te invitaron a ${empresa}`,
      [
        `Te sumaron ${como} a <strong>${empresa}</strong> en Atrium Studio, la app para seguir obras, presupuestos y gastos.`,
        "Para entrar, elegí tu contraseña con el botón de abajo.",
      ],
      "Elegir mi contraseña",
      datos.link,
      `La invitación vale hasta el ${hasta}. Si no esperabas este mail, ignoralo: sin elegir una contraseña no se crea ninguna cuenta.`,
    ),
    texto: `Te sumaron ${como} a ${datos.empresa} en Atrium Studio.\n\n` +
      `Para entrar, elegí tu contraseña en este link:\n${datos.link}\n\n` +
      `La invitación vale hasta el ${hasta}. Si no esperabas este mail, ignoralo.`,
  };
}

export function mailRecuperacion(datos: { link: string }): Mail {
  return {
    asunto: "Elegí una contraseña nueva para Atrium Studio",
    html: plantilla(
      "Contraseña nueva",
      ["Pediste elegir una contraseña nueva para entrar a Atrium Studio."],
      "Elegir una contraseña nueva",
      datos.link,
      "El link vale por 1 hora y sirve una sola vez. Si no lo pediste, ignorá este mail: tu contraseña sigue igual.",
    ),
    texto: "Pediste elegir una contraseña nueva para Atrium Studio.\n\n" +
      `Elegila en este link (vale por 1 hora):\n${datos.link}\n\n` +
      "Si no lo pediste, ignorá este mail: tu contraseña sigue igual.",
  };
}

/** Send with Resend; throws an Error with a message for the user. */
export async function enviarConResend(
  apiKey: string,
  remitente: string,
  para: string,
  mail: Mail,
  fetcher: typeof fetch = fetch,
  responderA = "",
): Promise<void> {
  let r: Response;
  try {
    r = await fetcher("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        from: remitente,
        to: [para],
        subject: mail.asunto,
        html: mail.html,
        text: mail.texto,
        ...(responderA ? { reply_to: responderA } : {}),
      }),
      signal: AbortSignal.timeout(10_000),
    });
  } catch {
    throw new Error("el servicio de mails no respondió");
  }
  if (!r.ok) {
    let detalle = "";
    try {
      detalle = String((await r.json())?.message ?? "");
    } catch {
      // the status is enough
    }
    throw new Error(`el servicio de mails respondió ${r.status}${detalle ? `: ${detalle}` : ""}`);
  }
}
