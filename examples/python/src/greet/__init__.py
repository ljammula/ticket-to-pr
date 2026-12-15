"""Say hello."""


def hello(name: str = "") -> str:
    """Greet name, or the world when name is empty."""
    return f"hello, {name or 'world'}"
