"""A sample trip for a new account, so the app isn't empty on day one: a long weekend in Lisbon with real places
(their positions written in, so no lookups or AI are needed), a hotel and a plan with one place left to fit in.
Removing it takes its places and booking with it."""

from datetime import date, timedelta
from typing import Optional

from .db import Database

SAMPLE_KEY = "sample_trip"

# name, category, neighbourhood, latitude, longitude, day, time of day, summary
PLACES = [
    ("Castelo de São Jorge", "attraction", "Alfama", 38.7139, -9.1335, 1, "morning",
     "The Moorish castle on the highest hill, with the best view over the red roofs to the river."),
    ("Time Out Market Lisboa", "food", "Cais do Sodré", 38.7069, -9.1459, 1, "lunch",
     "Dozens of the city's best cooks under one roof. Go early or late to get a seat."),
    ("Miradouro da Senhora do Monte", "attraction", "Graça", 38.7192, -9.1328, 1, "evening",
     "The highest viewpoint in the old town. Locals bring a drink for sunset."),
    ("Cervejaria Ramiro", "food", "Intendente", 38.7206, -9.1355, 1, "dinner",
     "Garlic prawns, clams and a steak sandwich to finish, the Lisbon way."),
    ("Torre de Belém", "attraction", "Belém", 38.6916, -9.2160, 2, "morning",
     "The 16th-century tower ships sailed past on the way out to the world."),
    ("Pastéis de Belém", "dessert", "Belém", 38.6975, -9.2032, 2, "lunch",
     "The original custard tarts, warm, with cinnamon and sugar."),
    ("LX Factory", "shopping", "Alcântara", 38.7033, -9.1784, 2, "afternoon",
     "An old textile mill full of bookshops, studios and cafés."),
    ("Park Bar", "drinks", "Bairro Alto", 38.7115, -9.1473, 2, "evening",
     "A rooftop bar hidden on top of a car park, looking over the river."),
    ("A Vida Portuguesa", "shopping", "Chiado", 38.7104, -9.1418, None, None,
     "Portuguese soaps, tins and ceramics in beautiful old packaging."),
]


def get(db: Database) -> Optional[dict]:
    found = db.get_setting(SAMPLE_KEY)
    if found and db.get_trip(found.get("trip_id", "")):
        return found
    return None


def create(db: Database) -> dict:
    """Makes the sample trip (once): three days in Lisbon a month from now."""
    existing = get(db)
    if existing:
        return existing
    trip = db.create_trip("Lisbon weekend (sample)", "Lisbon", "Portugal")
    start = date.today() + timedelta(days=30)
    db.update_trip(trip.id, start_date=start.isoformat(), day_count=3,
                   day_titles=["Castle, market and sunset", "Belém and the river", "Your day"], planned_by="manual")
    ids = []
    order: dict[int, int] = {}
    for name, cat, area, lat, lng, day, when, summary in PLACES:
        place = db.add_place(name=name, category=cat, neighborhood=area, city="Lisbon", country="Portugal",
                             latitude=lat, longitude=lng, summary=summary, confidence=1.0)
        db.add_to_trip(trip.id, place.id)
        if day:
            order[day] = order.get(day, 0) + 1
            db.update_place(place.id, trip.id, day_number=day, day_order=order[day], time_of_day=when)
        ids.append(place.id)
    db.add_booking(trip.id, kind="hotel", title="Memmo Alfama", start_at=f"{start.isoformat()}T15:00",
                   end_at=(start + timedelta(days=2)).isoformat(), address="Travessa das Merceeiras 27, Lisbon",
                   notes="A sample booking", source="manual")
    found = {"trip_id": trip.id, "place_ids": ids}
    db.set_setting(SAMPLE_KEY, found)
    return found


def remove(db: Database) -> None:
    found = db.get_setting(SAMPLE_KEY)
    if not found:
        return
    if db.get_trip(found.get("trip_id", "")):
        db.delete_trip(found["trip_id"])
    for pid in found.get("place_ids", []):
        if db.get_place(pid):
            db.delete_place(pid)
    db.set_setting(SAMPLE_KEY, None)
