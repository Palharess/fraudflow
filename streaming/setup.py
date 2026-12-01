"""Empacota os módulos do pipeline para os workers do Dataflow (run.sh passa --setup_file)."""
from setuptools import setup

setup(name="fraudflow-streaming", version="3.0", py_modules=["limpeza", "pontuacao"])
