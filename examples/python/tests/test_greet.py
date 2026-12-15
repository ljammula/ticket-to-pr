from greet import hello


def test_hello_world() -> None:
    assert hello() == "hello, world"


def test_hello_name() -> None:
    assert hello("Ada") == "hello, Ada"
