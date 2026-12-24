"""Sending email (password reset codes) through Resend's HTTP API."""

import logging

import httpx

log = logging.getLogger(__name__)


async def send(api_key: str, sender: str, to: str, subject: str, text: str) -> bool:
    if not api_key:
        return False
    try:
        async with httpx.AsyncClient(timeout=15) as client:
            r = await client.post("https://api.resend.com/emails", headers={"Authorization": f"Bearer {api_key}"},
                                  json={"from": sender, "to": [to], "subject": subject, "text": text})
    except httpx.HTTPError as e:
        log.warning("Email couldn't be sent: %s", e)
        return False
    if r.status_code >= 300:
        log.warning("Email service refused a message (%s): %s", r.status_code, r.text[:200])
        return False
    return True
